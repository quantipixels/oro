import OroCore
import XCTest

final class HotkeyMachineTests: XCTestCase {
    private typealias Key = HotkeyMachine.KeyEvent
    private let option = Hotkey.rightOption
    private let f5 = Hotkey(keyCode: 96, modifiers: 0, name: "F5")
    private let command: UInt64 = 0x100000

    private func machine(_ hotkey: Hotkey, delay: TimeInterval = 0.3) -> HotkeyMachine {
        HotkeyMachine(hotkey: hotkey, modifierCodes: [56, 61], delay: delay)
    }

    private let optionDown = HotkeyMachine.Event.key(Key(kind: .modifiers, code: 61, modifierDown: true))
    private let optionUp = HotkeyMachine.Event.key(Key(kind: .modifiers, code: 61))
    private func down(_ code: UInt16, modifiers: UInt64 = 0, isRepeat: Bool = false) -> HotkeyMachine.Event {
        .key(Key(kind: .down, code: code, modifiers: modifiers, isRepeat: isRepeat))
    }
    private func up(_ code: UInt16) -> HotkeyMachine.Event { .key(Key(kind: .up, code: code)) }

    /// Presses the hotkey and starts its delay.
    private func hold(_ m: inout HotkeyMachine, _ event: HotkeyMachine.Event) {
        _ = m.handle(event)
        _ = m.handle(.touched)
    }

    func testTap() {
        var m = machine(option)
        XCTAssertEqual(m.handle(optionDown), [.touch])
        XCTAssertEqual(m.handle(.touched), [.startDelay(0.3)])
        XCTAssertEqual(m.handle(optionUp), [.cancelDelay, .abandon])
    }

    func testHold() {
        var m = machine(option)
        hold(&m, optionDown)
        XCTAssertEqual(m.handle(.delayElapsed), [.press])
        XCTAssertEqual(m.handle(optionUp), [.release])
    }

    func testNoDelayPressesAtOnce() {
        var m = machine(option, delay: 0)
        XCTAssertEqual(m.handle(optionDown), [.press])
        XCTAssertEqual(m.handle(optionUp), [.release])
    }

    func testDelayIsReadOnceTheAppHasBeenTold() {
        var m = machine(option)
        _ = m.handle(optionDown)
        m.delay = 1
        XCTAssertEqual(m.handle(.touched), [.startDelay(1)])
    }

    func testShortcutBeforeTheDelayAbandons() {
        var m = machine(option)
        hold(&m, optionDown)
        XCTAssertEqual(m.handle(down(0)), [.cancelDelay, .abandon])
        XCTAssertEqual(m.handle(optionUp), [])
    }

    func testShortcutAfterTheDelayCancelsOnKeyDownOnly() {
        var m = machine(option)
        hold(&m, optionDown)
        _ = m.handle(.delayElapsed)
        XCTAssertEqual(m.handle(up(0)), [])
        XCTAssertEqual(m.handle(down(0)), [.cancel])
        XCTAssertEqual(m.handle(optionUp), [])
    }

    func testLateTimerDoesNothing() {
        var m = machine(option)
        hold(&m, optionDown)
        _ = m.handle(optionUp)
        XCTAssertEqual(m.handle(.delayElapsed), [])
    }

    func testTappedNormalKeyIsReplayed() {
        var m = machine(f5)
        XCTAssertEqual(m.handle(down(96)), [.holdKey, .touch, .swallow])
        _ = m.handle(.touched)
        XCTAssertEqual(m.handle(up(96)), [.cancelDelay, .abandon, .replay, .swallow])
    }

    func testKeyRepeatIsSwallowedWhileHeld() {
        var m = machine(f5)
        hold(&m, down(96))
        XCTAssertEqual(m.handle(down(96, isRepeat: true)), [.swallow])
        _ = m.handle(.delayElapsed)
        XCTAssertEqual(m.handle(down(96, isRepeat: true)), [.swallow])
        XCTAssertEqual(m.handle(up(96)), [.release, .swallow])
    }

    func testCombinationNeedsItsExactModifiers() {
        var m = machine(Hotkey(keyCode: 2, modifiers: command, name: "⌘D"))
        XCTAssertEqual(m.handle(down(2)), [])
        XCTAssertEqual(m.handle(up(2)), [])
        XCTAssertEqual(m.handle(down(2, modifiers: command)), [.holdKey, .touch, .swallow])
    }

    func testChangingTheHotkeyMidHoldFollowsTheNewKey() {
        var m = machine(f5)
        hold(&m, down(96))
        m.hotkey = option
        XCTAssertEqual(m.handle(up(96)), [.cancelDelay, .abandon])
    }

    func testEscapeTakenKeepsItsRepeatAndRelease() {
        var m = machine(option)
        let escape = Key(kind: .down, code: escapeKey)
        XCTAssertEqual(m.handle(.key(escape)), [.askEscape])
        XCTAssertEqual(m.handle(.escapeAnswered(escape, taken: true)), [.swallow])
        XCTAssertEqual(m.handle(down(escapeKey, isRepeat: true)), [.swallow])
        XCTAssertEqual(m.handle(up(escapeKey)), [.swallow])
        XCTAssertEqual(m.handle(up(escapeKey)), [])
    }

    func testEscapeNotTakenGoesThroughAndStillCountsAsAShortcut() {
        var m = machine(option)
        hold(&m, optionDown)
        let escape = Key(kind: .down, code: escapeKey)
        XCTAssertEqual(m.handle(.key(escape)), [.askEscape])
        XCTAssertEqual(m.handle(.escapeAnswered(escape, taken: false)), [.cancelDelay, .abandon])
        XCTAssertEqual(m.handle(down(escapeKey, isRepeat: true)), [])
        XCTAssertEqual(m.handle(up(escapeKey)), [])
    }

    func testEscapeWithModifiersIsNotAsked() {
        var m = machine(option)
        XCTAssertEqual(m.handle(down(escapeKey, modifiers: command)), [])
    }

    func testRecordingALoneModifier() {
        var m = machine(f5)
        m.record()
        XCTAssertEqual(m.handle(optionDown), [])
        XCTAssertEqual(m.handle(.key(Key(kind: .modifiers, code: 61, name: { "Right ⌥" }))), [.recorded(option)])
        XCTAssertFalse(m.isRecording)
    }

    func testRecordingACombinationSwallowsItsRepeatAndRelease() {
        var m = machine(option)
        m.record()
        // ⇧ goes down first, but the key pressed with it makes this a combination.
        XCTAssertEqual(m.handle(.key(Key(kind: .modifiers, code: 56, modifierDown: true))), [])
        let new = Hotkey(keyCode: 2, modifiers: command, name: "⌘D")
        XCTAssertEqual(m.handle(.key(Key(kind: .down, code: 2, modifiers: command, name: { "⌘D" }))),
                       [.recorded(new), .swallow])
        XCTAssertEqual(m.handle(down(2, isRepeat: true)), [.swallow])
        XCTAssertEqual(m.handle(up(2)), [.swallow])
        XCTAssertEqual(m.handle(up(2)), [])
    }

    func testRecordingEscapeRecordsNothing() {
        var m = machine(option)
        m.record()
        XCTAssertEqual(m.handle(down(escapeKey)), [.recorded(nil), .swallow])
        XCTAssertEqual(m.handle(up(escapeKey)), [.swallow])
    }

    func testRecordingAbandonsAPressInProgress() {
        var m = machine(option)
        hold(&m, optionDown)
        m.record()
        XCTAssertEqual(m.handle(down(escapeKey)), [.cancelDelay, .abandon, .recorded(nil), .swallow])
    }

    func testRecordingWhileHeldReleasesFirst() {
        var m = machine(option)
        hold(&m, optionDown)
        _ = m.handle(.delayElapsed)
        m.record()
        XCTAssertEqual(m.handle(down(96)), [.release, .recorded(Hotkey(keyCode: 96, modifiers: 0, name: "")), .swallow])
    }

    func testLettingGoWhileRecordingReleases() {
        var m = machine(option)
        hold(&m, optionDown)
        _ = m.handle(.delayElapsed)
        m.record()
        XCTAssertEqual(m.handle(optionUp), [.release])
        XCTAssertTrue(m.isRecording)

        var normal = machine(f5)
        hold(&normal, down(96))
        _ = normal.handle(.delayElapsed)
        normal.record()
        XCTAssertEqual(normal.handle(up(96)), [.release, .swallow])
    }

    func testHeldEscapeThatWasNotTakenIsNotAskedAgain() {
        var m = machine(option)
        XCTAssertEqual(m.handle(.escapeAnswered(Key(kind: .down, code: escapeKey), taken: false)), [])
        XCTAssertEqual(m.handle(down(escapeKey, isRepeat: true)), [])
    }

    func testTapRestoredEndsAPressWhoseKeyIsUp() {
        var m = machine(option)
        hold(&m, optionDown)
        XCTAssertEqual(m.handle(.tapRestored(hotkeyDown: true)), [])
        XCTAssertEqual(m.handle(.tapRestored(hotkeyDown: false)), [.cancelDelay, .abandon])
        hold(&m, optionDown)
        _ = m.handle(.delayElapsed)
        XCTAssertEqual(m.handle(.tapRestored(hotkeyDown: false)), [.release])
        XCTAssertEqual(m.handle(.tapRestored(hotkeyDown: false)), [])
        XCTAssertEqual(m.handle(.tapRestored(hotkeyDown: true)), [])
    }

    func testTapRestoredDoesNotReplayAWaitingKey() {
        var m = machine(f5)
        hold(&m, down(96))
        XCTAssertEqual(m.handle(.tapRestored(hotkeyDown: false)), [.cancelDelay, .abandon])
        XCTAssertEqual(m.handle(up(96)), [])
    }

    private func toggling() -> HotkeyMachine {
        var m = machine(option)
        _ = m.handle(.mode(toggle: true))
        return m
    }

    private func option(_ isDown: Bool, at time: UInt64 = 0, othersHeld: Bool = false) -> HotkeyMachine.Event {
        .key(Key(kind: .modifiers, code: 61, modifierDown: isDown, othersHeld: othersHeld, time: time))
    }

    private let settle = HotkeyMachine.Effect.startDelay(HotkeyMachine.tapSettle)

    private func assertCleanTap(_ m: inout HotkeyMachine, line: UInt = #line) {
        XCTAssertEqual(m.handle(option(true)), [.touch], line: line)
        XCTAssertEqual(m.handle(.touched), [], line: line)  // no delay timer
        XCTAssertEqual(m.handle(option(false)), [settle], line: line)
        XCTAssertEqual(m.handle(.delayElapsed), [.press, .release], line: line)
    }

    func testToggleTapPressesOnACleanRelease() {
        var m = toggling()
        assertCleanTap(&m)
        assertCleanTap(&m)  // the tap that stops is the same
    }

    func testToggleTapUsedWithSomethingElseIsAbandoned() {
        var m = toggling()
        assertCleanTap(&m)
        for other in [down(0), up(0), .key(Key(kind: .modifiers, code: 56, modifierDown: true))] {
            hold(&m, optionDown)
            XCTAssertEqual(m.handle(other), [.cancelDelay, .abandon])
            XCTAssertEqual(m.handle(optionUp), [])
        }
        let escape = Key(kind: .down, code: escapeKey)
        hold(&m, optionDown)
        XCTAssertEqual(m.handle(.key(escape)), [.askEscape])
        XCTAssertEqual(m.handle(.escapeAnswered(escape, taken: true)), [.swallow, .cancelDelay, .abandon])
        XCTAssertEqual(m.handle(optionUp), [])
        XCTAssertEqual(m.handle(option(true, othersHeld: true)), [])
        XCTAssertEqual(m.handle(option(false)), [])
        assertCleanTap(&m)
    }

    func testOnlyWhatHappenedWhileTheKeyWasDownSpoilsAToggleTap() {
        for (click, clean) in [(9, true), (10, false), (15, false), (20, false), (21, true), (0, false)] {
            for arrivesLate in [false, true] {
                var m = toggling()
                _ = m.handle(.unseen(at: 1))  // an older click
                hold(&m, option(true, at: 10))
                var effects: [HotkeyMachine.Effect] = []
                if !arrivesLate { effects += m.handle(.unseen(at: UInt64(click))) }
                effects += m.handle(option(false, at: 20))
                if arrivesLate { effects += m.handle(.unseen(at: UInt64(click))) }
                effects += m.handle(.delayElapsed)
                // A click with no time is taken as happening when it arrives, which is inside the tap either way.
                XCTAssertEqual(effects.contains(.press), clean, "click at \(click), late: \(arrivesLate)")
                XCTAssertEqual(effects.contains(.abandon), !clean, "click at \(click), late: \(arrivesLate)")
            }
        }
        var m = toggling()
        // A click that came with the key and another after it, both ahead of the release.
        hold(&m, option(true, at: 30))
        XCTAssertEqual(m.handle(.unseen(at: 35)) + m.handle(.unseen(at: 45)), [])
        XCTAssertEqual(m.handle(option(false, at: 40)), [.cancelDelay, .abandon])
        // A click the listening tap delivered before the key tap delivered the press it came with.
        _ = m.handle(.unseen(at: 55))
        hold(&m, option(true, at: 50))
        XCTAssertEqual(m.handle(option(false, at: 60)), [.cancelDelay, .abandon])
    }

    /// In a stall a quick ⌥-click can arrive as mouse down, mouse up, and only then the keys.
    func testAClickDeliveredWholeAheadOfItsKeysSpoilsAToggleTap() {
        var m = toggling()
        for at in 1...100 { _ = m.handle(.unseen(at: UInt64(at))) }  // older ones don't fill it up
        XCTAssertEqual(m.handle(.unseen(at: 115)) + m.handle(.unseen(at: 130)), [])
        hold(&m, option(true, at: 110))
        XCTAssertEqual(m.handle(option(false, at: 120)), [.cancelDelay, .abandon])
    }

    func testWhatFollowsAReleaseEndsTheWaitForClicks() {
        var m = toggling()
        hold(&m, optionDown)
        XCTAssertEqual(m.handle(optionUp), [settle])
        // A quick second tap: the first counts, then the second begins.
        XCTAssertEqual(m.handle(optionDown), [.cancelDelay, .press, .release, .touch])
        XCTAssertEqual(m.handle(.touched), [])
        XCTAssertEqual(m.handle(optionUp), [settle])
        XCTAssertEqual(m.handle(down(escapeKey)), [.cancelDelay, .press, .release, .askEscape])
        hold(&m, optionDown)
        _ = m.handle(optionUp)
        XCTAssertEqual(m.handle(down(0)), [.cancelDelay, .press, .release])
        for event in [HotkeyMachine.Event.mode(toggle: false), .tapRestored(hotkeyDown: false), .unseen(at: 0)] {
            _ = m.handle(.mode(toggle: true))
            hold(&m, optionDown)
            _ = m.handle(optionUp)
            XCTAssertEqual(m.handle(event), [.cancelDelay, .abandon])
            XCTAssertEqual(m.handle(.delayElapsed), [])
        }
    }

    func testChangingTheModeEndsThePressInProgress() {
        var m = machine(option)
        hold(&m, optionDown)
        XCTAssertEqual(m.handle(.mode(toggle: true)), [.cancelDelay, .abandon])
        XCTAssertEqual(m.handle(.delayElapsed), [])
        XCTAssertEqual(m.handle(optionUp), [])
        hold(&m, optionDown)
        XCTAssertEqual(m.handle(.mode(toggle: false)), [.cancelDelay, .abandon])
        XCTAssertEqual(m.handle(optionUp), [])
        hold(&m, optionDown)
        _ = m.handle(.delayElapsed)
        XCTAssertEqual(m.handle(.mode(toggle: false)), [])  // no change, nothing ends
        XCTAssertEqual(m.handle(.mode(toggle: true)), [.release])
    }

    func testTapRestoredAbandonsAToggleTap() {
        var m = toggling()
        assertCleanTap(&m)
        for stillDown in [true, false] {
            hold(&m, optionDown)
            XCTAssertEqual(m.handle(.tapRestored(hotkeyDown: stillDown)), [.cancelDelay, .abandon])
            XCTAssertEqual(m.handle(optionUp), [])
        }
    }

    func testRepeatsWhileRecordingDoNotBecomeTheHotkey() {
        var m = machine(f5)
        m.record()
        XCTAssertEqual(m.handle(down(96, isRepeat: true)), [.swallow])
        XCTAssertTrue(m.isRecording)
    }

    func testCancellingARecordingLeavesAHeldDictation() {
        for (hotkey, press, release) in [(option, optionDown, optionUp), (f5, down(96), up(96))] {
            var m = machine(hotkey)
            hold(&m, press)
            _ = m.handle(.delayElapsed)
            m.record()
            XCTAssertEqual(m.handle(down(escapeKey)), [.recorded(nil), .swallow])
            XCTAssertEqual(m.handle(release).first, .release)
        }
    }

    func testRandomSequencesLeaveNothingStuck() {
        var random = Random(state: 1)
        var toggleTaps = 0
        for sequence in 0..<5000 {
            var world = World(machine: machine(option), random: random)
            for _ in 0..<60 { world.step() }
            world.settle()
            random = world.random
            toggleTaps += world.toggleTaps
            XCTAssertEqual(world.faults, [], "sequence \(sequence)")
            XCTAssertFalse(world.touched, "sequence \(sequence) left the microphone open")
            XCTAssertFalse(world.pressed, "sequence \(sequence) left a press without its end")
            if !world.faults.isEmpty || world.touched || world.pressed { break }
        }
        XCTAssertGreaterThan(toggleTaps, 1000)
    }

    func testCancelledRecordingLeavesKeysAlone() {
        var m = machine(option)
        m.record()
        m.cancelRecording()
        XCTAssertEqual(m.handle(down(96)), [])
    }
}

private struct Random: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {  // xorshift
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        return state
    }
}

/// A keyboard, mouse and media keys, the listener that performs the machine's effects, and its own idea of a clean tap.
private struct World {
    var machine: HotkeyMachine
    var random: Random
    var faults: [String] = []
    var touched = false  // a `.touch` still owed its `.press` or `.abandon`
    var pressed = false
    var toggleTaps = 0
    let modifiers: Set<UInt16> = [56, 61]
    var held: Set<UInt16> = []
    var clock: UInt64 = 1
    var onTheWay: [UInt64] = []  // clicks made but not yet delivered
    var toggle = false
    var tapOff = false
    var timer = false
    var clean = false  // the hotkey is down and nothing has spoiled the tap
    var owed = false  // a clean tap was let go, and may press

    private mutating func chance(_ one: Int) -> Bool { Int.random(in: 0..<one, using: &random) == 0 }

    mutating func step() {
        clock += 1
        switch Int.random(in: 0..<20, using: &random) {
        case 0..<10:
            // The hotkey's own key is the likeliest, so that taps and holds happen often.
            flip(chance(2) ? machine.hotkey.keyCode : [56, 61, 96, 0, escapeKey].randomElement(using: &random)!)
        case 10:
            if held.contains(machine.hotkey.keyCode) { clean = false }
            onTheWay.append(clock)
            if chance(2) { deliver() }
        case 11, 12: fire()
        case 13:
            if chance(3) {
                (toggle, clean, owed) = (!toggle, false, false)
                perform(machine.handle(.mode(toggle: toggle)))
            }
        case 14:
            if chance(3) { machine.isRecording ? machine.cancelRecording() : machine.record() }
        case 15:
            if chance(3) { (tapOff, clean) = (true, false) }
        case 16, 17:
            if tapOff { restore() }
        default:
            if !tapOff, let code = held.subtracting(modifiers).min() { key(code, down: true, isRepeat: true) }
        }
    }

    /// Lets go of everything, as a user eventually does.
    mutating func settle() {
        if tapOff { restore() }
        machine.cancelRecording()
        for code in held.sorted() { flip(code) }
        fire()
    }

    private mutating func fire() {
        deliver()  // within the wait, by definition
        guard timer else { return }
        timer = false
        perform(machine.handle(.delayElapsed))
    }

    private mutating func deliver() {
        let clicks = onTheWay
        onTheWay = []
        for click in clicks { perform(machine.handle(.unseen(at: click))) }
    }

    private mutating func restore() {
        (tapOff, owed) = (false, false)
        perform(machine.handle(.tapRestored(hotkeyDown: held.contains(machine.hotkey.keyCode))))
    }

    private mutating func flip(_ code: UInt16) {
        let down = held.remove(code) == nil
        if down { held.insert(code) }
        if !tapOff { key(code, down: down) }
    }

    private mutating func key(_ code: UInt16, down: Bool, isRepeat: Bool = false) {
        if timer { deliver() }  // a click in flight arrives within the wait
        clock += 1
        let others = !held.intersection(modifiers).subtracting([code]).isEmpty
        let event = HotkeyMachine.KeyEvent(
            kind: modifiers.contains(code) ? .modifiers : down ? .down : .up, code: code,
            modifierDown: down && modifiers.contains(code), isRepeat: isRepeat, othersHeld: others, time: clock)
        if code != machine.hotkey.keyCode { clean = false } else if down { clean = !others } else { owed = clean }
        perform(machine.handle(.key(event)))
    }

    private mutating func perform(_ effects: [HotkeyMachine.Effect]) {
        for effect in effects {
            switch effect {
            case .swallow, .holdKey, .replay: break
            case .askEscape:
                let escape = HotkeyMachine.KeyEvent(kind: .down, code: escapeKey)
                perform(machine.handle(.escapeAnswered(escape, taken: chance(2))))
            case .touch:
                if touched || pressed { faults.append("touched twice") }
                touched = true
                if chance(8) { step() }  // whatever happens while the app is being told
                perform(machine.handle(.touched))
            case .abandon:
                if !touched { faults.append("abandon without touch") }
                touched = false
            case .press:
                if pressed { faults.append("pressed twice") }
                if toggle && modifiers.contains(machine.hotkey.keyCode) {
                    if owed { toggleTaps += 1 } else { faults.append("unclean toggle press") }
                    owed = false
                }
                touched = false
                pressed = true
            case .release, .cancel:
                if !pressed { faults.append("end without press") }
                pressed = false
            case .startDelay: timer = true
            case .cancelDelay: timer = false
            case .recorded(let key): if let key { machine.hotkey = key }
            }
        }
    }
}
