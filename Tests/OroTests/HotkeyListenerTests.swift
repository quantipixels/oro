import AppKit
import OroCore
import XCTest
@testable import Oro

/// Callbacks that call back into the listener, which the machine's own tests can't reach.
final class HotkeyListenerTests: XCTestCase {
    private let listener = HotkeyListener(hotkey: .rightOption)

    /// Whether the listener swallows the event.
    @discardableResult
    private func send(_ type: CGEventType, key: UInt16, flags: CGEventFlags = [], at time: UInt64? = nil) -> Bool {
        let event = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: type == .keyDown)!
        event.type = type
        event.flags = flags
        event.timestamp = time ?? now()
        return withExtendedLifetime(event) { listener.handle(type, event) == nil }
    }

    private func now() -> UInt64 { clock_gettime_nsec_np(CLOCK_UPTIME_RAW) }

    /// Delivers to the listening tap's callback.
    private func watch(_ type: CGEventType, at time: UInt64) {
        let event = type.rawValue == 14 ? systemEvent(subtype: 8) : CGEvent(source: nil)!
        event.type = type
        event.timestamp = time
        listener.watch(type, event)
    }

    private func systemEvent(subtype: Int16) -> CGEvent {
        NSEvent.otherEvent(with: .systemDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                           context: nil, subtype: subtype, data1: 0, data2: 0)!.cgEvent!
    }

    /// Lets the wait after a toggle tap run out.
    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

    func testTheReleaseCarriesItsEventsTime() {
        var times: [TimeInterval?] = []
        listener.delay = 0
        listener.onRelease = { [self] in times.append(listener.eventTime) }
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        let event = CGEvent(keyboardEventSource: nil, virtualKey: 61, keyDown: false)!
        event.type = .flagsChanged
        event.timestamp = 12_500_000_000  // nanoseconds since startup
        _ = listener.handle(.flagsChanged, event)
        XCTAssertEqual(times, [12.5])
        XCTAssertNil(listener.eventTime, "only while the event is handled")
    }

    func testRecordedKeyBecomesTheHotkey() {
        listener.record { _ in }
        send(.keyDown, key: 96)
        XCTAssertEqual(listener.hotkey.keyCode, 96)
    }

    func testRecordingStartedFromOnAbandonKeepsItsOwnCallback() {
        var first: [UInt16?] = []
        var second: [UInt16?] = []
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        listener.onAbandon = { [self] in listener.record { second.append($0?.keyCode) } }
        listener.record { first.append($0?.keyCode) }
        send(.keyDown, key: 96)
        XCTAssertEqual(first, [96])
        XCTAssertEqual(second, [])
        send(.keyDown, key: 97)
        XCTAssertEqual(second, [97])
    }

    func testRecordingStartedFromOnEscapeDoesNotCaptureThatEscape() {
        var recorded = 0
        listener.onEscape = { [self] in
            listener.record { _ in recorded += 1 }
            return true
        }
        XCTAssertTrue(send(.keyDown, key: escapeKey))
        XCTAssertEqual(recorded, 0)
    }

    /// Presses the hotkey past its delay, then has macOS switch the tap off.
    private func holdThroughATapGap(downAtPress: Bool, downAfter: Bool,
                                    off: CGEventType = .tapDisabledByTimeout) -> [String] {
        var events: [String] = []
        var down = downAtPress
        listener.delay = 0
        listener.isKeyDown = { _ in down }
        listener.onPress = { events.append("press") }
        listener.onRelease = { events.append("release") }
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        down = downAfter
        send(off, key: 0)
        return events
    }

    func testKeyLetGoWhileTheTapWasOffIsReleased() {
        XCTAssertEqual(holdThroughATapGap(downAtPress: true, downAfter: false), ["press", "release"])
    }

    func testKeyLetGoWhileUserInputSwitchedTheTapOffIsReleased() {
        XCTAssertEqual(holdThroughATapGap(downAtPress: true, downAfter: false, off: .tapDisabledByUserInput),
                       ["press", "release"])
    }

    func testKeyStillDownAfterTheTapWasOffIsKept() {
        XCTAssertEqual(holdThroughATapGap(downAtPress: true, downAfter: true), ["press"])
    }

    func testKeyWhoseStateCannotBeReadIsKept() {
        XCTAssertEqual(holdThroughATapGap(downAtPress: false, downAfter: false), ["press"])
    }

    private let bothOptions = CGEventFlags(rawValue: CGEventFlags.maskAlternate.rawValue | 0x60)

    private func log() -> () -> [String] {
        var events: [String] = []
        listener.onTouch = { events.append("touch") }
        listener.onAbandon = { events.append("abandon") }
        listener.onPress = { events.append("press") }
        listener.onRelease = { events.append("release") }
        return { events }
    }

    func testRightOptionReleasedWhileLeftIsHeldIsARelease() {
        let events = log()
        listener.delay = 0
        send(.flagsChanged, key: 61, flags: bothOptions)
        send(.flagsChanged, key: 61, flags: bothOptions.subtracting(CGEventFlags(rawValue: 0x40)))
        XCTAssertEqual(events(), ["press", "release"])
    }

    func testToggleTapNeedsNoOtherModifierHeld() {
        let events = log()
        listener.setToggle(true)
        for held in [bothOptions, [.maskAlternate, .maskCommand], [.maskAlternate, .maskSecondaryFn]] {
            send(.flagsChanged, key: 61, flags: held)
            send(.flagsChanged, key: 61, flags: held.subtracting(.maskAlternate))
        }
        settle()
        XCTAssertEqual(events(), [])
    }

    /// The listening tap may deliver a click after the key tap has delivered the release that followed it.
    func testClickArrivingAfterTheReleaseSpoilsTheTapItWasMadeIn() {
        XCTAssertTrue(watchedTypes.contains { $0.rawValue == 14 })  // volume, brightness and media keys
        let events = log()
        listener.setToggle(true)
        for type in [CGEventType.leftMouseDown, .scrollWheel, CGEventType(rawValue: 14)!] {
            let down = now()
            send(.flagsChanged, key: 61, flags: .maskAlternate, at: down)
            send(.flagsChanged, key: 61, at: down + 2000)
            watch(type, at: down + 1000)
            settle()
        }
        XCTAssertEqual(events(), ["touch", "abandon", "touch", "abandon", "touch", "abandon"])
    }

    func testClickOutsideTheTapLeavesItCounting() {
        let events = log()
        listener.setToggle(true)
        let down = now()
        watch(.leftMouseDown, at: down - 1000)  // just before the tap
        send(.flagsChanged, key: 61, flags: .maskAlternate, at: down)
        send(.flagsChanged, key: 61, at: down + 2000)
        watch(.leftMouseDown, at: down + 3000)  // just after it, inside the wait
        XCTAssertEqual(events(), ["touch"])  // not yet
        settle()
        XCTAssertEqual(events(), ["touch", "press", "release"])
    }

    /// A page still gliding after the fingers have left the trackpad is not the key being used.
    func testAPageStillGlidingLeavesTheTapCounting() {
        let events = log()
        listener.setToggle(true)
        for momentum in [Int64(2), 0] {  // gliding, then a real scroll
            send(.flagsChanged, key: 61, flags: .maskAlternate)
            let scroll = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: 5, wheel2: 0, wheel3: 0)!
            scroll.setIntegerValueField(.scrollWheelEventMomentumPhase, value: momentum)
            scroll.timestamp = now()
            listener.watch(.scrollWheel, scroll)
            send(.flagsChanged, key: 61)
            settle()
        }
        XCTAssertEqual(events(), ["touch", "press", "release", "touch", "abandon"])
    }

    /// Software may post events that carry no time.
    func testEventsWithNoTimeAreTakenAsNow() {
        let events = log()
        listener.setToggle(true)
        send(.flagsChanged, key: 61, flags: .maskAlternate, at: 0)
        send(.flagsChanged, key: 61, at: 0)
        settle()
        send(.flagsChanged, key: 61, flags: .maskAlternate, at: 0)
        send(.flagsChanged, key: 61, at: 0)
        watch(.leftMouseDown, at: 0)
        settle()
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        watch(.tapDisabledByTimeout, at: 1)  // what was missed is unknown, whenever this says it was
        send(.flagsChanged, key: 61)
        settle()
        send(.flagsChanged, key: 61, flags: .maskAlternate, at: 0)
        let during = now()
        send(.flagsChanged, key: 61, at: 0)
        watch(.leftMouseDown, at: during)  // a timed click between two keys without a time
        settle()
        XCTAssertEqual(events(), ["touch", "press", "release"] + Array(repeating: ["touch", "abandon"], count: 3).joined())
    }

    func testEscapeStraightAfterATapFindsThePressCounted() {
        var events: [String] = []
        listener.setToggle(true)
        listener.onPress = { events.append("press") }
        listener.onEscape = {
            events.append("escape")
            return false
        }
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        send(.flagsChanged, key: 61)
        send(.keyDown, key: escapeKey)
        XCTAssertEqual(events, ["press", "escape"])
    }

    /// Sticky Keys, power and sleep arrive as the same type as the media keys, under other subtypes.
    func testOnlyTheMediaKeySubtypeOfSystemEventsSpoilsATap() {
        let events = log()
        listener.setToggle(true)
        for subtype: Int16 in [1, 7, 11, 100, 113, 8] {
            send(.flagsChanged, key: 61, flags: .maskAlternate)
            let event = systemEvent(subtype: subtype)
            event.timestamp = now()
            listener.watch(CGEventType(rawValue: 14)!, event)
            send(.flagsChanged, key: 61)
            settle()
        }
        XCTAssertEqual(events(), Array(repeating: ["touch", "press", "release"], count: 5).joined() + ["touch", "abandon"])
    }

    /// Stand-ins for the two taps: plain ports, so that nothing is asked of macOS.
    func testARefusedOrDeadListeningTapIsSaidOnceAndMadeAgain() {
        listener.setToggle(true)
        let events = log()
        var refused = true
        var watchers: [CFMachPort] = []
        var said: [Bool] = []  // whether each line said it was back
        listener.delay = 0
        listener.isKeyDown = { _ in true }
        listener.isEnabled = { CFMachPortIsValid($0) }
        listener.report = { said.append($0.contains("back")) }
        listener.makeTap = { options, _, _, _ in
            if options == .listenOnly, refused { return nil }
            let port = CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)!
            if options == .listenOnly { watchers.append(port) }
            return port
        }
        XCTAssertTrue(listener.start())  // the hotkey works without it
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        XCTAssertTrue(listener.start())
        XCTAssertEqual(said, [false])
        refused = false
        XCTAssertTrue(listener.start())
        XCTAssertTrue(listener.start())  // one that works is left alone
        XCTAssertEqual(said, [false, true])
        XCTAssertEqual(watchers.count, 1)
        watchers.forEach(CFMachPortInvalidate)
        XCTAssertTrue(listener.start())
        XCTAssertTrue(listener.isWatching)
        XCTAssertEqual(watchers.count, 2)
        XCTAssertEqual(said, [false, true, false, true])
        XCTAssertEqual(events(), ["touch"])  // the toggle tap in progress throughout was not touched
    }

    func testAWatcherThatStaysOffIsNeverSaidToBeBack() {
        listener.setToggle(true)
        var said: [String] = []
        var watcher: CFMachPort?
        listener.isEnabled = { $0 !== watcher }
        listener.switchOn = { _ in }
        listener.report = { said.append($0) }
        listener.makeTap = { options, _, _, _ in
            let port = CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)!
            if options == .listenOnly { watcher = port }
            return port
        }
        for _ in 1...3 { XCTAssertTrue(listener.start()) }
        XCTAssertEqual(said.count, 1)
        XCTAssertFalse(said[0].contains("back"))
    }

    func testAWatcherSwitchedOffIsSwitchedBackOn() {
        listener.setToggle(true)
        var off: [CFMachPort] = []
        var watchers: [CFMachPort] = []
        var said: [String] = []
        listener.isEnabled = { port in !off.contains { $0 === port } }
        listener.switchOn = { port in off.removeAll { $0 === port } }
        listener.report = { said.append($0) }
        listener.makeTap = { options, _, _, _ in
            let port = CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)!
            if options == .listenOnly { watchers.append(port) }
            return port
        }
        XCTAssertTrue(listener.start())
        off = watchers
        XCTAssertTrue(listener.start())
        XCTAssertTrue(listener.isWatching)
        XCTAssertEqual(watchers.count, 1, "the same one, not a new one")
        XCTAssertEqual(said, [])
    }

    /// The key went down and up while Oro was stalled: by the time the key down is handled, the key reads up.
    func testKeyDownHandledLateDoesNotEndTrustInTheReading() {
        let events = log()
        var readable = true
        listener.delay = 0
        listener.isKeyDown = { _ in readable }
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        send(.flagsChanged, key: 61)
        readable = false
        send(.flagsChanged, key: 61, flags: .maskAlternate, at: now() - 1_000_000_000)
        send(.tapDisabledByTimeout, key: 0)
        XCTAssertEqual(events(), ["press", "release", "press", "release"])
    }

    func testKeyIsNotTrustedToBeUpBecauseAnEarlierPressCouldBeRead() {
        let events = log()
        var readable = true
        listener.delay = 0
        listener.isKeyDown = { _ in readable }
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        send(.flagsChanged, key: 61)
        readable = false
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        send(.tapDisabledByTimeout, key: 0)
        XCTAssertEqual(events(), ["press", "release", "press"])
    }

    func testRestartMakesFreshTapsEvenWhenTheOldOnesSayTheyAreOn() {
        listener.setToggle(true)
        var taps: [CFMachPort] = []
        var watchers: [CFMachPort] = []
        listener.isEnabled = { CFMachPortIsValid($0) }
        listener.makeTap = { options, _, _, _ in
            let port = CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)!
            if options == .listenOnly { watchers.append(port) } else { taps.append(port) }
            return port
        }
        XCTAssertTrue(listener.start())
        XCTAssertTrue(listener.start())
        XCTAssertEqual(taps.count, 1, "start leaves a tap that is on alone")
        XCTAssertTrue(listener.restart())
        XCTAssertEqual(taps.count, 2)
        XCTAssertEqual(watchers.count, 2)
        XCTAssertFalse(CFMachPortIsValid(taps[0]))
        XCTAssertFalse(CFMachPortIsValid(watchers[0]))
        XCTAssertTrue(listener.isRunning)
        XCTAssertTrue(listener.isWatching)
    }

    func testATapSwitchedOffIsReported() {
        var said: [String] = []
        listener.report = { said.append($0) }
        send(.tapDisabledByTimeout, key: 0)
        send(.tapDisabledByUserInput, key: 0)
        XCTAssertEqual(said.count, 2)
        XCTAssertTrue(said.first?.contains("timeout") == true)
        XCTAssertTrue(said.last?.contains("user input") == true)
    }

    func testReleaseInsideOnPressIsSeen() {
        var events: [String] = []
        listener.delay = 0
        listener.onPress = { [self] in
            events.append("press")
            send(.flagsChanged, key: 61)
        }
        listener.onRelease = { events.append("release") }
        send(.flagsChanged, key: 61, flags: .maskAlternate)
        XCTAssertEqual(events, ["press", "release"])
    }

    func testHoldModeDoesNotCreateWatcherTap() {
        var watcherCalls = 0
        listener.isEnabled = { CFMachPortIsValid($0) }
        listener.makeTap = { options, _, _, _ in
            if options == .listenOnly { watcherCalls += 1 }
            return CFMachPortCreate(nil, { _, _, _, _ in }, nil, nil)!
        }
        XCTAssertTrue(listener.start())
        XCTAssertTrue(listener.isRunning)
        XCTAssertTrue(listener.isWatching)
        XCTAssertEqual(watcherCalls, 0)

        listener.setToggle(true)
        XCTAssertEqual(watcherCalls, 1)
        XCTAssertTrue(listener.isWatching)

        listener.setToggle(false)
        XCTAssertEqual(watcherCalls, 1)
        XCTAssertTrue(listener.isWatching)
    }
}
