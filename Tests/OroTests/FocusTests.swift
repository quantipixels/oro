import ApplicationServices
import XCTest
@testable import Oro

/// An app that answers from a table and counts what it is asked.
private final class FakeApp {
    var attributes: [AXUIElement: [String: CFTypeRef]] = [:]
    var movable = false
    var togetherFails = false
    var missing: CFTypeRef = {
        var error = AXError.noValue
        return AXValueCreate(.axError, &error)!
    }()
    private(set) var calls = 0

    var ask: Focus.Ask {
        Focus.Ask(together: { element, names in
            self.calls += 1
            return self.togetherFails ? nil : names.map { self.attributes[element]?[$0] ?? self.missing }
        }, one: { element, name in
            self.calls += 1
            if let value = self.attributes[element]?[name] { return (value, .success) }
            if CFGetTypeID(self.missing) == AXValueGetTypeID() {
                var err = AXError.noValue
                if AXValueGetValue(self.missing as! AXValue, .axError, &err) { return (nil, err) }
            }
            return (nil, .noValue)
        }, settable: { _, _ in
            self.calls += 1
            return self.movable
        })
    }
}

final class FocusTests: XCTestCase {
    private let fake = FakeApp()
    // Stand-ins that are never messaged: each is only a key in the fake's table.
    private let field = AXUIElementCreateApplication(90_001)
    private let group = AXUIElementCreateApplication(90_002)
    private let area = AXUIElementCreateApplication(90_003)
    private let window = AXUIElementCreateApplication(90_004)

    private func point(_ type: AXValueType) -> AXValue {
        var point = CGPoint(x: 1, y: 2), size = CGSize(width: 30, height: 4)
        return type == .cgPoint ? AXValueCreate(type, &point)! : AXValueCreate(type, &size)!
    }

    private func set(_ element: AXUIElement, _ role: String, parent: AXUIElement? = nil) {
        fake.attributes[element] = [kAXRoleAttribute: role as CFString]
        fake.attributes[element]?[kAXParentAttribute] = parent
    }

    private func textField(in parent: AXUIElement) {
        set(field, kAXTextFieldRole, parent: parent)
        fake.attributes[field]?[kAXPositionAttribute] = point(.cgPoint)
        fake.attributes[field]?[kAXSizeAttribute] = point(.cgSize)
        fake.attributes[field]?[kAXWindowAttribute] = window
        fake.attributes[window] = [kAXTitleAttribute: "Note" as CFString]
    }

    private func read() -> Focus { Focus.box(field, app: 7, ask: fake.ask) }

    func testANativeFieldIsReadInThreeCalls() {
        textField(in: window)
        set(window, kAXWindowRole)
        fake.attributes[window]?[kAXTitleAttribute] = "Note" as CFString
        let box = read()
        XCTAssertTrue(box.editable)
        XCTAssertTrue(box.native)
        XCTAssertEqual(box.secure, .no)
        XCTAssertEqual(box.place, "AXTextField@1.0,2.0,30.0x4.0")
        XCTAssertEqual(box.title, "Note")
        XCTAssertTrue(box.window.map { CFEqual($0, window) } == true)
        XCTAssertEqual(fake.calls, 3)  // the box, its parent, the window's title
    }

    func testAWebFieldIsReadInFourCalls() {
        textField(in: group)
        set(group, kAXGroupRole, parent: area)
        set(area, "AXWebArea", parent: window)
        let box = read()
        XCTAssertTrue(box.editable)
        XCTAssertFalse(box.native)
        XCTAssertEqual(fake.calls, 4)  // the box, two parents, the window's title
    }

    /// Each missing value arrives as an error, or as null, in its place.
    func testMissingAttributesBehaveAsMissing() {
        for missing in [fake.missing, kCFNull as CFTypeRef] {
            fake.missing = missing
            set(field, kAXTextFieldRole)
            let box = read()
            XCTAssertTrue(box.editable, "enabled unless it says otherwise")
            XCTAssertNil(box.place)
            XCTAssertNil(box.window)
            XCTAssertNil(box.title)
            XCTAssertEqual(box.secure, .no)
        }
    }

    func testDisabledSecureAndProtectedBoxesAreTold() {
        set(field, kAXTextFieldRole)
        fake.attributes[field]?[kAXEnabledAttribute] = kCFBooleanFalse
        XCTAssertFalse(read().editable)
        set(field, kAXTextFieldRole)
        fake.attributes[field]?[kAXSubroleAttribute] = kAXSecureTextFieldSubrole as CFString
        XCTAssertEqual(read().secure, .yes)
        set(field, kAXTextFieldRole)
        fake.attributes[field]?["AXProtectedContent"] = kCFBooleanTrue
        XCTAssertEqual(read().secure, .yes)
    }

    func testAnotherRoleIsEditableWhenItsCursorMoves() {
        set(field, kAXGroupRole)
        XCTAssertFalse(read().editable)
        fake.movable = true
        XCTAssertTrue(read().editable)
    }

    func testWhenTheOneCallFailsEachAttributeIsAskedFor() {
        textField(in: window)
        set(window, kAXWindowRole)
        fake.togetherFails = true
        let box = read()
        XCTAssertTrue(box.editable)
        XCTAssertTrue(box.native)
        XCTAssertNotNil(box.place)
    }

    func testAnAppIsAskedOnceUnlessItsAnswerCouldChange() {
        for (answer, final) in [(AXError.success, true), (.attributeUnsupported, true), (.cannotComplete, false),
                                (.notImplemented, false), (.apiDisabled, false), (.failure, false)] {
            var answered = Focus.Answered()
            answered.record(5, started: 100, answer)
            XCTAssertEqual(answered.contains(5, started: 100), final, "\(answer.rawValue)")
        }
    }

    func testANewAppWithAnOldProcessIdIsAsked() {
        var answered = Focus.Answered()
        answered.record(5, started: 100, .success)
        XCTAssertFalse(answered.contains(5, started: 101))
        XCTAssertFalse(answered.contains(5, started: nil))
        answered.record(6, started: nil, .success)
        XCTAssertFalse(answered.contains(6, started: nil))
    }

    func testAProcessHasAStartTime() {
        let mine = Focus.startTime(of: getpid())
        XCTAssertNotNil(mine)
        XCTAssertEqual(mine, Focus.startTime(of: getpid()))
        XCTAssertNotEqual(mine, Focus.startTime(of: 1))
        XCTAssertNil(Focus.startTime(of: 99_999_999))
    }

    func testFallbackReadsFocusedWindowAndMarksSecureUnknown() {
        fake.attributes[field] = [kAXRoleAttribute: kAXApplicationRole as CFString,
                                  kAXFocusedWindowAttribute: window]
        fake.attributes[window] = [kAXTitleAttribute: "Terminal" as CFString]
        let box = Focus.box(field, app: 7, ask: fake.ask, isFallback: true, bundleID: "com.apple.Terminal")
        XCTAssertTrue(box.isFallback)
        XCTAssertEqual(box.secure, .unknown)
        XCTAssertFalse(box.editable)
        XCTAssertFalse(box.native)
        XCTAssertEqual(box.title, "Terminal")
        XCTAssertTrue(box.window.map { CFEqual($0, window) } == true)
    }

    func testFailedSecurityReadIsSecureUnknown() {
        var err = AXError.cannotComplete
        fake.missing = AXValueCreate(.axError, &err)!
        set(field, kAXTextFieldRole)
        let box = read()
        XCTAssertEqual(box.secure, .unknown)
        XCTAssertEqual(box.focusError, .cannotComplete)
    }

    func testFinderDesktopRequiresBundleIDAndNilWindow() {
        let desktop = Focus(element: field, app: 10, editable: false, secure: .no, native: false,
                            place: nil, window: nil, title: nil, isFallback: true, bundleID: "com.apple.finder")
        XCTAssertTrue(desktop.isFinderDesktop)
        let finderWindow = Focus(element: field, app: 10, editable: true, secure: .no, native: true,
                                 place: nil, window: window, title: "Downloads", isFallback: false, bundleID: "com.apple.finder")
        XCTAssertFalse(finderWindow.isFinderDesktop)
    }

    func testTitleNormalizationStripsBadgeAndDirtyDot() {
        XCTAssertEqual(Focus.normalizeTitle("(3) Slack - #general"), "Slack - #general")
        XCTAssertEqual(Focus.normalizeTitle("● main.swift"), "main.swift")
        XCTAssertEqual(Focus.normalizeTitle("main.swift ●"), "main.swift")
        XCTAssertEqual(Focus.normalizeTitle("Inbox (12)"), "Inbox")
        XCTAssertNil(Focus.normalizeTitle("   "))
        XCTAssertNil(Focus.normalizeTitle(nil))
    }

    // Negative test 4: Same-window tab switch / role mismatch / fallback-to-fallback / mixed fallback-vs-element.
    func testSameRejectsTabSwitchRoleMismatchAndFallbackMismatches() {
        let winA = AXUIElementCreateApplication(91_001)
        let winB = AXUIElementCreateApplication(91_002)
        let elA = AXUIElementCreateApplication(91_010)
        let elB = AXUIElementCreateApplication(91_011)
        let frame1 = CGRect(x: 10, y: 10, width: 100, height: 30)
        let frame2 = CGRect(x: 10, y: 10, width: 100, height: 35)  // overlapping (growth)

        // Element-to-element: overlapping frame + normalized title matches
        let boxA = Focus(element: elA, app: 7, editable: true, secure: .no, native: false,
                         place: nil, window: winA, title: "(1) Chat", role: kAXTextAreaRole, frame: frame1)
        let boxB = Focus(element: elB, app: 7, editable: true, secure: .no, native: false,
                         place: nil, window: winA, title: "Chat", role: kAXTextAreaRole, frame: frame2)
        XCTAssertTrue(boxA.same(as: boxB))

        // Tab switch (different title in same window) -> refused
        let tabSwitched = Focus(element: elB, app: 7, editable: true, secure: .no, native: false,
                                place: nil, window: winA, title: "Other Tab", role: kAXTextAreaRole, frame: frame2)
        XCTAssertEqual(boxA.sameReason(as: tabSwitched), "title_mismatch")

        // Role mismatch in same window -> refused
        let roleChanged = Focus(element: elB, app: 7, editable: true, secure: .no, native: false,
                                place: nil, window: winA, title: "Chat", role: kAXTextFieldRole, frame: frame2)
        XCTAssertEqual(boxA.sameReason(as: roleChanged), "role_mismatch")

        // Fallback-to-fallback: NEVER uses CFEqual on element
        let fbA = Focus(element: elA, app: 7, editable: false, secure: .unknown, native: false,
                        place: nil, window: winA, title: "zsh", isFallback: true)
        let fbSameWinDiffTitle = Focus(element: elA, app: 7, editable: false, secure: .unknown, native: false,
                                       place: nil, window: winA, title: "vim", isFallback: true)
        XCTAssertEqual(fbA.sameReason(as: fbSameWinDiffTitle), "fallback_title_mismatch")

        let fbDiffWin = Focus(element: elA, app: 7, editable: false, secure: .unknown, native: false,
                              place: nil, window: winB, title: "zsh", isFallback: true)
        XCTAssertEqual(fbA.sameReason(as: fbDiffWin), "fallback_window_mismatch")

        let fbNoWin = Focus(element: elA, app: 7, editable: false, secure: .unknown, native: false,
                            place: nil, window: nil, title: "zsh", isFallback: true)
        XCTAssertEqual(fbA.sameReason(as: fbNoWin), "fallback_window_presence")

        let fbNoTitle = Focus(element: elA, app: 7, editable: false, secure: .unknown, native: false,
                              place: nil, window: winA, title: nil, isFallback: true)
        XCTAssertEqual(fbA.sameReason(as: fbNoTitle), "fallback_title_presence")

        // Mixed fallback-vs-element with mismatched title -> refused
        XCTAssertEqual(fbA.sameReason(as: boxA), "fallback_title_mismatch")
        // Mixed fallback-vs-element with matching window + title -> allowed
        let fbMatch = Focus(element: elA, app: 7, editable: false, secure: .unknown, native: false,
                            place: nil, window: winA, title: "Chat", isFallback: true)
        XCTAssertTrue(fbMatch.same(as: boxA))
    }

    // Case 2: App switch during transcription (main.swift PID rejection helper).
    func testAcceptTargetRejectsDifferentPid() {
        let box = Focus(element: field, app: 42, editable: true, secure: .no, native: true,
                        place: nil, window: nil, title: nil)
        XCTAssertNotNil(Focus.acceptTarget(box, pinnedPid: 42))
        XCTAssertNotNil(Focus.acceptTarget(box, pinnedPid: nil))
        XCTAssertNil(Focus.acceptTarget(box, pinnedPid: 99))
        XCTAssertNil(Focus.acceptTarget(nil, pinnedPid: 42))
    }

    // Case 4: Fallback same(as:) when window and title are unreadable in BOTH reads.
    func testFallbackSameWhenWindowAndTitleUnreadableInBothReads() {
        let elA = AXUIElementCreateApplication(92_001)
        let elB = AXUIElementCreateApplication(92_002)
        let fb1 = Focus(element: elA, app: 7, editable: false, secure: .unknown, native: false,
                        place: nil, window: nil, title: nil, isFallback: true)
        let fb2 = Focus(element: elB, app: 7, editable: false, secure: .unknown, native: false,
                        place: nil, window: nil, title: nil, isFallback: true)
        XCTAssertTrue(fb1.hasUnreadableWindowAndTitle)
        XCTAssertTrue(fb2.hasUnreadableWindowAndTitle)
        XCTAssertNil(fb1.sameReason(as: fb2))
        XCTAssertTrue(fb1.same(as: fb2))
    }

    // verifyForPaste re-checks security, window, and title (including failure -> .unknown).
    func testVerifyForPasteReChecksSecurityWindowAndTitle() {
        textField(in: window)
        set(window, kAXWindowRole)
        fake.attributes[window]?[kAXTitleAttribute] = "Note" as CFString
        let initial = read()
        XCTAssertEqual(initial.secure, .no)

        // Still safe.
        let safe = initial.verifyForPaste(ask: fake.ask)
        XCTAssertEqual(safe.secure, .no)
        XCTAssertEqual(safe.title, "Note")

        // Became a password field.
        fake.attributes[field]?[kAXSubroleAttribute] = kAXSecureTextFieldSubrole as CFString
        let secured = initial.verifyForPaste(ask: fake.ask)
        XCTAssertEqual(secured.secure, .yes)

        // Security read fails with cannotComplete -> .unknown with focusError.
        fake.attributes[field]?.removeValue(forKey: kAXSubroleAttribute)
        var err = AXError.cannotComplete
        fake.missing = AXValueCreate(.axError, &err)!
        let failed = initial.verifyForPaste(ask: fake.ask)
        XCTAssertEqual(failed.secure, .unknown)
        XCTAssertEqual(failed.focusError, .cannotComplete)

        // Fallback stays .unknown.
        let fb = Focus(element: field, app: 7, editable: false, secure: .unknown, native: false,
                       place: nil, window: window, title: "Old", isFallback: true)
        fake.attributes[field]?[kAXFocusedWindowAttribute] = window
        let verifiedFb = fb.verifyForPaste(ask: fake.ask)
        XCTAssertEqual(verifiedFb.secure, .unknown)
        XCTAssertTrue(verifiedFb.isFallback)
    }

    // P2-2: Three-state menu AXPress outcome.
    func testPressMenuItemThreeStateOutcome() {
        XCTAssertEqual(Focus.pressMenuItem(field) { _ in .success }, .pressed)
        XCTAssertEqual(Focus.pressMenuItem(field) { _ in .cannotComplete }, .unknown)
        XCTAssertEqual(Focus.pressMenuItem(field) { _ in .failure }, .rejected)
    }
}
