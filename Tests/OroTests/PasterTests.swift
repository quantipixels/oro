import ApplicationServices
import AppKit
import OroCore
import XCTest
@testable import Oro

private final class TestClock {
    var now: TimeInterval = 100
    private var timers: [(due: TimeInterval, work: () -> Void)] = []

    func after(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        timers.append((now + delay, work))
    }

    func runAll(limit: Int = 500) {
        var count = 0
        while !timers.isEmpty, count < limit {
            timers.sort { $0.due < $1.due }
            let next = timers.removeFirst()
            now = max(now, next.due)
            next.work()
            count += 1
        }
        XCTAssertTrue(timers.isEmpty, "timers did not settle")
    }
}

final class PasterTests: XCTestCase {
    private func box(app: pid_t = 42, editable: Bool = true, secure: Focus.Secure = .no,
                     native: Bool = true, isFallback: Bool = false, bundleID: String? = nil,
                     window: AXUIElement? = nil, title: String? = nil) -> Focus {
        Focus(element: AXUIElementCreateApplication(app), app: app, editable: editable, secure: secure,
              native: native, place: nil, window: window, title: title, isFallback: isFallback,
              bundleID: bundleID, role: editable ? kAXTextFieldRole : "")
    }

    func testABoxThatIsNowAPasswordFieldIsRefused() {
        let target = box(secure: .no)
        XCTAssertNil(Paster.refusal(of: box(secure: .no), for: target))
        XCTAssertEqual(Paster.refusal(of: box(secure: .yes), for: target), "Password field")
        XCTAssertEqual(Paster.refusal(of: nil, for: target), "Focus moved")
    }

    private func runDeliver(_ text: String, target: Focus?, targetPid: pid_t? = 42,
                            configure: (inout Paster.Deps, TestClock, NSPasteboard) -> Void)
        -> (outcome: PasteOutcome?, clock: TestClock, board: NSPasteboard) {
        let clock = TestClock()
        let board = NSPasteboard.withUniqueName()
        board.clearContents()
        board.setString("original", forType: .string)
        var deps = Paster.Deps()
        deps.now = { clock.now }
        deps.after = { clock.after($0, $1) }
        deps.readOffMain = { work, done in done(work()) }
        deps.changeCount = { board.changeCount }
        deps.copyTransient = { copyTransientToClipboard($0, to: board) }
        deps.saveClipboard = { SavedClipboard(board) }
        deps.restoreClipboard = { $0.restore(to: board, ifStill: $1) }
        deps.axTrusted = { true }
        deps.postEventAccess = { true }
        deps.isSecureInput = { false }
        deps.hasKeyWindow = { false }
        deps.frontmostPid = { 42 }
        deps.ownPid = 1
        deps.heldModifiers = { [] }
        deps.keyLookup = { 9 }
        deps.currentFocus = { target }
        deps.verifyFocus = { $0 }
        deps.insertText = { _, _ in .rejected }
        deps.readCaret = { _ in nil }
        deps.readCharCount = { _ in nil }
        deps.readSelectedTextLength = { _ in nil }
        deps.postEvent = { _ in }
        deps.findMenuPaste = { _ in nil }
        deps.pressMenuItem = { _ in .rejected }
        configure(&deps, clock, board)

        let paster = Paster(deps: deps)
        var outcome: PasteOutcome?
        paster.deliver(text, to: target, targetPid: targetPid) { outcome = $0 }
        clock.runAll()
        return (outcome, clock, board)
    }

    // Negative test 1a: Unreadable editable/non-editable AX field (secure == .unknown) must NOT unchecked-⌘V paste.
    func testSecureUnknownEditableAndNonEditableDoNotPaste() {
        for editable in [true, false] {
            var postedCount = 0
            let target = box(editable: editable, secure: .unknown, native: false, isFallback: false)
            let result = runDeliver("secret", target: target) { deps, _, _ in
                deps.postEvent = { _ in postedCount += 1 }
            }
            defer { result.board.releaseGlobally() }
            XCTAssertEqual(postedCount, 0, "editable=\(editable)")
            if case .kept(let msg) = result.outcome {
                XCTAssertTrue(msg.hasPrefix(Config.LateClick.trigger), msg)
            } else {
                XCTFail("expected kept, got \(String(describing: result.outcome))")
            }
            XCTAssertEqual(result.board.string(forType: .string), "secret")
        }
    }

    // Negative test 1b: IsSecureEventInputEnabled() == true must NOT paste (no insert, no ⌘V, no AXMenuBar).
    func testSecureInputActiveBlocksAllPastePaths() {
        var insertCount = 0, postCount = 0, menuCount = 0
        let target = box(editable: true, secure: .no, native: true)
        let result = runDeliver("hello", target: target) { deps, _, _ in
            deps.isSecureInput = { true }
            deps.insertText = { _, _ in insertCount += 1; return .inserted }
            deps.postEvent = { _ in postCount += 1 }
            deps.pressMenuItem = { _ in menuCount += 1; return .pressed }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(insertCount, 0)
        XCTAssertEqual(postCount, 0)
        XCTAssertEqual(menuCount, 0)
        XCTAssertEqual(result.outcome, .kept("\(Paster.secureInputMessage) · text is on the clipboard"))
        XCTAssertEqual(result.board.string(forType: .string), "hello")
    }

    // Negative test 2: App switch between cmdDown and vDown refuses AND sends cmdUp with Command flag cleared.
    func testAppSwitchBetweenCmdDownAndVDownSendsCmdUpAndRefuses() {
        var posted: [(key: CGKeyCode, down: Bool, flags: CGEventFlags, tag: Int64)] = []
        var frontmost: pid_t = 42
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hello", target: target) { deps, _, _ in
            deps.frontmostPid = { frontmost }
            deps.readCaret = { _ in 0 }
            deps.postEvent = { event in
                let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
                let down = key == Paster.commandVirtualKey ? event.flags.contains(.maskCommand) : event.type == .keyDown
                let tag = event.getIntegerValueField(.eventSourceUserData)
                posted.append((key, down, event.flags, tag))
                if key == Paster.commandVirtualKey && down {
                    frontmost = 99  // app switches right after cmdDown!
                }
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(posted.count, 2, "must send cmdDown then cmdUp only")
        XCTAssertEqual(posted[0].key, Paster.commandVirtualKey)
        XCTAssertTrue(posted[0].down)
        XCTAssertEqual(posted[0].tag, HotkeyListener.syntheticEventTag)
        XCTAssertEqual(posted[1].key, Paster.commandVirtualKey)
        XCTAssertFalse(posted[1].down)
        XCTAssertFalse(posted[1].flags.contains(.maskCommand), "cmdUp must clear Command flag")
        XCTAssertEqual(posted[1].tag, HotkeyListener.syntheticEventTag)
        if case .kept(let msg) = result.outcome {
            XCTAssertTrue(msg.hasPrefix("Focus moved"), msg)
        } else {
            XCTFail("expected Focus moved, got \(String(describing: result.outcome))")
        }
    }

    // Negative test 3: Oro's MenuPanel open (NSApp.keyWindow != nil) while another app is frontmost refuses paste.
    func testOroKeyWindowOpenRefusesPaste() {
        var postCount = 0, insertCount = 0
        let target = box(editable: true, secure: .no, native: true)
        let result = runDeliver("hello", target: target) { deps, _, _ in
            deps.hasKeyWindow = { true }
            deps.frontmostPid = { 42 }
            deps.postEvent = { _ in postCount += 1 }
            deps.insertText = { _, _ in insertCount += 1; return .inserted }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(postCount, 0)
        XCTAssertEqual(insertCount, 0)
        if case .kept(let msg) = result.outcome {
            XCTAssertTrue(msg.hasPrefix("Focus moved"), msg)
        } else {
            XCTFail("expected kept Focus moved, got \(String(describing: result.outcome))")
        }
    }

    // Negative test 5: User copy after early SavedClipboard snapshot retakes or aborts safely.
    func testUserCopyAfterEarlySnapshotRetakesSnapshot() {
        var saveCalls = 0
        var caretReads = 0
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hello", target: target) { deps, _, board in
            deps.saveClipboard = {
                saveCalls += 1
                let snap = SavedClipboard(board)
                if saveCalls == 1 {
                    // Simulate user copying something right after the pre-snapshot.
                    board.clearContents()
                    board.setString("user-copy-2", forType: .string)
                }
                return snap
            }
            deps.readCaret = { _ in
                caretReads += 1
                return caretReads == 1 ? 0 : 5
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(saveCalls, 2, "must retake snapshot when changeCount changed")
        XCTAssertEqual(result.outcome, .pasted)
        XCTAssertEqual(result.board.string(forType: .string), "user-copy-2", "must restore the newer user copy")
    }

    // Negative test 6: Late AX landing (timeout) does NOT fall back to duplicate ⌘V insertion.
    func testAxDirectTimeoutDoesNotFallBackToCmdV() {
        var postCount = 0
        let target = box(editable: true, secure: .no, native: true)
        let result = runDeliver("hello", target: target) { deps, _, _ in
            deps.readCaret = { _ in 0 }
            deps.insertText = { _, _ in .timeout }
            deps.postEvent = { _ in postCount += 1 }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(postCount, 0, "must never double-paste with ⌘V after AX timeout")
        if case .kept(let msg) = result.outcome {
            XCTAssertTrue(msg.hasPrefix("Couldn't confirm the paste"), msg)
        } else {
            XCTFail("expected kept timeout message, got \(String(describing: result.outcome))")
        }
    }

    // Verify AXMenuBar is used INSTEAD of CGEvent ⌘V only when postEventAccess == false.
    func testMissingPostEventAccessUsesMenuBarInsteadOfCGEvent() {
        var postCount = 0, menuCount = 0, caretReads = 0
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hi", target: target) { deps, _, _ in
            deps.postEventAccess = { false }
            deps.postEvent = { _ in postCount += 1 }
            deps.findMenuPaste = { _ in AXUIElementCreateApplication(42) }
            deps.pressMenuItem = { _ in menuCount += 1; return .pressed }
            deps.readCaret = { _ in
                caretReads += 1
                return caretReads == 1 ? 0 : 2
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(postCount, 0)
        XCTAssertEqual(menuCount, 1)
        XCTAssertEqual(result.outcome, .pasted)
        XCTAssertEqual(result.board.string(forType: .string), "original")
    }

    // Verify missing postEventAccess does NOT block direct AX insertion.
    func testMissingPostEventAccessStillAllowsDirectAXInsert() {
        var menuCount = 0, caretReads = 0
        let target = box(editable: true, secure: .no, native: true)
        let result = runDeliver("hi", target: target) { deps, _, _ in
            deps.postEventAccess = { false }
            deps.insertText = { _, _ in .inserted }
            deps.findMenuPaste = { _ in AXUIElementCreateApplication(42) }
            deps.pressMenuItem = { _ in menuCount += 1; return .pressed }
            deps.readCaret = { _ in
                caretReads += 1
                return caretReads == 1 ? 0 : 2
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(menuCount, 0)
        XCTAssertEqual(result.outcome, .pasted)
    }

    // Verify .maskSecondaryFn wait is capped at 150 ms and paste still posts.
    func testFnModifierWaitIsCappedAt150ms() {
        var startTime: TimeInterval = 0
        var endTime: TimeInterval = 0
        var postedCount = 0
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hi", target: target) { deps, clock, _ in
            startTime = clock.now
            deps.heldModifiers = { .maskSecondaryFn }
            deps.postEvent = { _ in
                postedCount += 1
                endTime = clock.now
            }
        }
        defer { result.board.releaseGlobally() }
        // 150 ms fn cap + 25 ms post-copy delay + key cadence = ~195 ms (well below the 1000 ms cap for other modifiers)
        let elapsed = endTime - startTime
        XCTAssertEqual(postedCount, 4, "paste events must actually post after fn cap")
        XCTAssertGreaterThanOrEqual(elapsed, 0.14, "fn wait should not complete early, got \(elapsed)s")
        XCTAssertLessThan(elapsed, 0.3, "fn wait should be capped at 150 ms, got \(elapsed)s")
    }

    // Verify all 4 synthetic events carry syntheticEventTag and cmdUp clears Command flag.
    func testAllFourSyntheticEventsCarryTagAndExpectedFlags() {
        var posted: [(key: CGKeyCode, down: Bool, flags: CGEventFlags, tag: Int64)] = []
        let target = box(editable: false, secure: .unknown, native: false, isFallback: true)
        let result = runDeliver("hello", target: target) { deps, _, _ in
            deps.keyLookup = { 12 }  // simulated non-ANSI layout key
            deps.postEvent = { event in
                let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
                let down = key == Paster.commandVirtualKey ? event.flags.contains(.maskCommand) : event.type == .keyDown
                posted.append((
                    key,
                    down,
                    event.flags,
                    event.getIntegerValueField(.eventSourceUserData)
                ))
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(posted.count, 4)
        XCTAssertTrue(posted.allSatisfy { $0.tag == HotkeyListener.syntheticEventTag })
        XCTAssertEqual(posted.map(\.key), [Paster.commandVirtualKey, 12, 12, Paster.commandVirtualKey])
        XCTAssertEqual(posted.map(\.down), [true, true, false, false])
        XCTAssertTrue(posted[0].flags.contains(.maskCommand))
        XCTAssertTrue(posted[1].flags.contains(.maskCommand))
        XCTAssertTrue(posted[2].flags.contains(.maskCommand))
        XCTAssertFalse(posted[3].flags.contains(.maskCommand))
        if case .sent(let msg) = result.outcome {
            XCTAssertTrue(msg.hasPrefix("Sent"), msg)
        } else {
            XCTFail("expected Sent for app fallback, got \(String(describing: result.outcome))")
        }
        // Unchecked paste must NOT restore clipboard.
        XCTAssertEqual(result.board.string(forType: .string), "hello")
    }

    // P1: Flipping OS guard during AX menu walk must skip AXPress.
    func testGuardFlippedDuringMenuWalkSkipsAXPress() {
        var frontmost: pid_t = 42
        var pressCount = 0
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hello", target: target) { deps, _, _ in
            deps.postEventAccess = { false }
            deps.frontmostPid = { frontmost }
            deps.findMenuPaste = { _ in
                frontmost = 99  // user switched apps during menu walk
                return AXUIElementCreateApplication(42)
            }
            deps.pressMenuItem = { _ in
                pressCount += 1
                return .pressed
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(pressCount, 0, "must NOT press menu item after guard flips")
        if case .kept(let msg) = result.outcome {
            XCTAssertTrue(msg.hasPrefix("Focus moved"), msg)
        } else {
            XCTFail("expected Focus moved, got \(String(describing: result.outcome))")
        }
    }

    // P2-1: hasKeyWindow must never be called inside readOffMain.
    func testHasKeyWindowIsNotCalledInsideReadOffMain() {
        var inOffMain = false
        var calledOffMain = false
        var caretReads = 0
        let target = box(editable: true, secure: .no, native: true)
        let result = runDeliver("hi", target: target) { deps, _, _ in
            deps.readOffMain = { work, done in
                inOffMain = true
                let val = work()
                inOffMain = false
                done(val)
            }
            deps.hasKeyWindow = {
                if inOffMain { calledOffMain = true }
                return false
            }
            deps.insertText = { _, _ in .inserted }
            deps.readCaret = { _ in
                caretReads += 1
                return caretReads == 1 ? 0 : 2
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertFalse(calledOffMain, "NSApp.keyWindow must never be read off the main thread")
        XCTAssertEqual(result.outcome, .pasted)
    }

    // P2-2: Menu AXPress returning .unknown (e.g. .cannotComplete timeout) reports unchecked Sent.
    func testMenuPressUnknownReportsSentUnchecked() {
        var pressCount = 0
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hi", target: target) { deps, _, _ in
            deps.postEventAccess = { false }
            deps.findMenuPaste = { _ in AXUIElementCreateApplication(42) }
            deps.pressMenuItem = { _ in pressCount += 1; return .unknown }
            deps.readCaret = { _ in 0 }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(pressCount, 1)
        XCTAssertEqual(result.outcome, .sent("Sent · also on the clipboard"))
        XCTAssertEqual(result.board.string(forType: .string), "hi")
    }

    // Case 1b + P3: Secure Input turning on between cmdDown and vDown sends cmdUp, skips vDown, and reports place().
    func testSecureInputTurningOnBetweenCmdDownAndVDownSendsCmdUp() {
        var secure = false
        var posted: [(key: CGKeyCode, down: Bool, flags: CGEventFlags)] = []
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hello", target: target) { deps, _, board in
            deps.isSecureInput = { secure }
            deps.readCaret = { _ in 0 }
            deps.postEvent = { event in
                let key = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
                let down = key == Paster.commandVirtualKey ? event.flags.contains(.maskCommand) : event.type == .keyDown
                posted.append((key, down, event.flags))
                if key == Paster.commandVirtualKey && down {
                    secure = true
                    // Simulate user copying something else before refusal message is formatted.
                    board.clearContents()
                    board.setString("newer-user-copy", forType: .string)
                }
            }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(posted.count, 2, "must post cmdDown then cmdUp only")
        XCTAssertEqual(posted[0].key, Paster.commandVirtualKey)
        XCTAssertTrue(posted[0].down)
        XCTAssertEqual(posted[1].key, Paster.commandVirtualKey)
        XCTAssertFalse(posted[1].down)
        XCTAssertFalse(posted[1].flags.contains(.maskCommand))
        XCTAssertEqual(result.outcome, .kept("\(Paster.secureInputMessage) · text is in History"))
    }

    // Case 7: Unmoved cursor leaves clipboard unrestored (restore not called).
    func testUnmovedCursorDoesNotRestoreClipboard() {
        var restoreCalls = 0
        let target = box(editable: true, secure: .no, native: false)
        let result = runDeliver("hello", target: target) { deps, _, _ in
            deps.readCaret = { _ in 0 }  // never moves
            deps.restoreClipboard = { _, _ in restoreCalls += 1 }
        }
        defer { result.board.releaseGlobally() }
        XCTAssertEqual(restoreCalls, 0, "must not restore clipboard when cursor did not move")
        XCTAssertEqual(result.outcome, .kept("Paste didn't land · text is on the clipboard"))
        XCTAssertEqual(result.board.string(forType: .string), "hello")
    }

    // UCKeyTranslate virtual key lookup for 'v' returns a valid keycode deterministically.
    func testVirtualKeyForVReturnsValidKeyCode() {
        let first = Paster.virtualKeyForV()
        let second = Paster.virtualKeyForV()
        XCTAssertLessThan(first, 128)
        XCTAssertEqual(first, second)
    }
}
