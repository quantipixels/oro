import Foundation

public struct Hotkey: Codable, Equatable, Sendable {
    public var keyCode: UInt16
    public var modifiers: UInt64  // ⌃⌥⇧⌘ held with a normal key; 0 for a lone modifier key
    public var name: String

    public init(keyCode: UInt16, modifiers: UInt64, name: String) {
        self.keyCode = keyCode
        self.modifiers = modifiers
        self.name = name
    }

    public static let rightOption = Hotkey(keyCode: 61, modifiers: 0, name: "Right ⌥")
    public static let fn = Hotkey(keyCode: 63, modifiers: 0, name: "fn")
}

public let escapeKey: UInt16 = 53

/// The hotkey's rules, with no event tap or timer: events go in, and what to do comes out.
///
/// The hotkey counts once it has been held for `delay` seconds, so the key keeps its
/// usual job. A lone modifier used with another key is left alone, and a tapped normal
/// key is replayed. In toggle mode a lone modifier counts when it is released instead,
/// if nothing else happened while it was down. Keys and mouse events reach the caller by
/// different routes, in no fixed order, so it counts a moment after the release, and event
/// times say what happened while the key was down.
///
/// The caller performs the effects in order. Where the app gets a say before a rule finishes
/// (`.askEscape`, `.touch`), the rule carries on with a second event, so whatever the app does
/// in between is seen by the rest of it.
public struct HotkeyMachine {
    /// How long a released tap waits for a click that is still on its way.
    public static let tapSettle: TimeInterval = 0.03

    public struct KeyEvent {
        public enum Kind: Sendable { case down, up, modifiers }
        public var kind: Kind
        public var code: UInt16
        public var modifiers: UInt64  // which of ⌃⌥⇧⌘ are held
        public var modifierDown: Bool  // for a modifier key: whether its own flag is set
        public var isRepeat: Bool
        public var othersHeld: Bool  // for a modifier key: whether another modifier is down too
        public var time: UInt64  // when it happened, on the clock `.unseen` uses
        public var name: () -> String  // what to call this key if it's recorded

        public init(kind: Kind, code: UInt16, modifiers: UInt64 = 0, modifierDown: Bool = false,
                    isRepeat: Bool = false, othersHeld: Bool = false, time: UInt64 = 0,
                    name: @escaping () -> String = { "" }) {
            self.kind = kind
            self.code = code
            self.modifiers = modifiers
            self.modifierDown = modifierDown
            self.isRepeat = isRepeat
            self.othersHeld = othersHeld
            self.time = time
            self.name = name
        }
    }

    public enum Event {
        case key(KeyEvent)
        case escapeAnswered(KeyEvent, taken: Bool)  // follows `.askEscape`
        case touched  // follows `.touch`, once the app has been told
        case delayElapsed
        case mode(toggle: Bool)
        case unseen(at: UInt64)  // a click, drag, scroll or media key; 0 if its time is unknown
        case tapRestored(hotkeyDown: Bool)  // events may have been missed; whether the hotkey is down now
    }

    public enum Effect: Equatable, Sendable {
        case swallow  // keep this key from the focused app
        case askEscape  // ask the app whether Escape has a job, then send `.escapeAnswered`
        case touch  // tell the app, then send `.touched`
        case abandon, press, release, cancel
        case startDelay(TimeInterval), cancelDelay
        case holdKey, replay  // remember this key press; send it and this release on
        case recorded(Hotkey?)  // recording ended: make this the hotkey, unless nil
    }

    public var hotkey: Hotkey
    public var delay: TimeInterval
    private let modifierCodes: Set<UInt16>
    private var toggle = false
    public var isToggle: Bool { toggle }
    private var escapeTaken = false
    public private(set) var isRecording = false
    private var pendingModifier: UInt16?
    private var swallowedRecordedKey: UInt16?
    private var isDown = false
    private var waiting = false  // between `.touch` and its `.press` or `.abandon`
    private var tapStart: UInt64?  // when the key went down, while the wait is for a toggle tap
    private var tapEnd: UInt64?  // when it was let go, while the tap waits out `tapSettle`
    private var unseenTimes: [UInt64] = []  // the latest `.unseen`s, which can arrive ahead of the keys they came with

    public init(hotkey: Hotkey, modifierCodes: Set<UInt16>, delay: TimeInterval) {
        self.hotkey = hotkey
        self.modifierCodes = modifierCodes
        self.delay = delay
    }

    /// The next key pressed becomes the hotkey. Esc cancels and records nil.
    public mutating func record() {
        isRecording = true
        pendingModifier = nil
        swallowedRecordedKey = nil
    }

    public mutating func cancelRecording() {
        isRecording = false
        pendingModifier = nil
    }

    public mutating func handle(_ event: Event) -> [Effect] {
        var effects: [Effect] = []
        switch event {
        case .key(let key):
            // A key after a release leaves the tap no longer to wait.
            if tapEnd != nil {
                effects.append(.cancelDelay)
                countTap(&effects)
            }
            handle(key, &effects)
            if key.code != hotkey.keyCode, effects.last != .askEscape { spoilTap(&effects) }
        case .escapeAnswered(let key, let taken):
            if taken {
                escapeTaken = true
                effects.append(.swallow)
            } else {
                apply(key, &effects)
            }
            spoilTap(&effects)
        case .touched:
            if waiting, tapStart == nil { effects.append(.startDelay(delay)) }
        case .delayElapsed:
            if tapEnd != nil {
                countTap(&effects)
            } else if waiting {
                waiting = false
                setDown(true, &effects)
            }
        case .mode(let new):
            // A press belongs to the mode it began in, so it ends here.
            if new != toggle { release(&effects) }
            toggle = new
        case .unseen(let at):
            if at == 0 {
                spoilTap(&effects)  // no time to go by, so it is taken as happening now
            } else {
                unseenTimes = unseenTimes.suffix(63) + [at]  // a drag sends many
                if let start = tapStart, let end = tapEnd, unseen(from: start, to: end) { spoilTap(&effects) }
            }
        case .tapRestored(let hotkeyDown):
            spoilTap(&effects)  // something else may have happened unseen
            // A release that went unseen ends the press. A key found down never starts one.
            // Nothing is replayed: a tap this old could act in the wrong place.
            if !hotkeyDown { release(&effects) }
        }
        return effects
    }

    private mutating func handle(_ key: KeyEvent, _ effects: inout [Effect]) {
        if isRecording { return record(key, &effects) }
        if swallowedRecordedKey == key.code {
            if key.kind == .up {
                swallowedRecordedKey = nil
                return effects.append(.swallow)
            }
            if key.kind == .down, key.isRepeat { return effects.append(.swallow) }
            swallowedRecordedKey = nil
        }
        // Escape on its own is taken only when it had a job, and its repeats and
        // release are taken with it. Any other Escape goes through.
        if key.code == escapeKey, key.kind != .modifiers {
            if key.kind == .up {
                let taken = escapeTaken
                escapeTaken = false
                if taken { return effects.append(.swallow) }
            } else if escapeTaken, key.isRepeat {
                return effects.append(.swallow)
            } else if key.modifiers == 0, !key.isRepeat {  // a held Escape asks only once
                return effects.append(.askEscape)
            }
        }
        apply(key, &effects)
    }

    /// What a key does to the hotkey, once neither recording nor Escape has claimed it.
    private mutating func apply(_ key: KeyEvent, _ effects: inout [Effect]) {
        if modifierCodes.contains(hotkey.keyCode) {
            if key.code == hotkey.keyCode, key.kind == .modifiers {
                if key.modifierDown {
                    press(key, &effects)
                } else if let start = tapStart, !unseen(from: start, to: key.time) {
                    tapEnd = key.time
                    effects.append(.startDelay(Self.tapSettle))
                } else {
                    release(&effects)  // not a tap, or a click, scroll or media key came with it
                }
            } else if waiting {
                cancelWait(&effects)  // another key while the modifier is down: it's being used as a modifier
            } else if isDown, key.kind == .down {
                isDown = false  // the same, after the delay: ⌥ plus a key is typing, not dictating
                effects.append(.cancel)
            }
            return
        }
        guard key.code == hotkey.keyCode else { return }
        if key.kind == .down, isDown || waiting {
            effects.append(.swallow)  // key repeat while held
        } else if key.kind == .down, key.modifiers == hotkey.modifiers {
            effects.append(.holdKey)
            press(key, &effects)
            effects.append(.swallow)
        } else if key.kind == .up, waiting {
            cancelWait(&effects)
            effects += [.replay, .swallow]
        } else if key.kind == .up, isDown {
            release(&effects)
            effects.append(.swallow)
        }
    }

    private mutating func press(_ key: KeyEvent, _ effects: inout [Effect]) {
        guard !isDown, !waiting else { return }
        if toggle, modifierCodes.contains(hotkey.keyCode) {
            guard !key.othersHeld else { return }
            tapStart = key.time
        } else if delay <= 0 {
            return setDown(true, &effects)
        }
        waiting = true
        effects.append(.touch)
    }

    private mutating func release(_ effects: inout [Effect]) {
        if waiting { cancelWait(&effects) } else { setDown(false, &effects) }
    }

    private mutating func cancelWait(_ effects: inout [Effect]) {
        guard waiting else { return }
        waiting = false
        tapStart = nil
        tapEnd = nil
        effects += [.cancelDelay, .abandon]
    }

    private mutating func countTap(_ effects: inout [Effect]) {
        waiting = false
        tapStart = nil
        tapEnd = nil
        effects += [.press, .release]
    }

    private func unseen(from start: UInt64, to end: UInt64) -> Bool {
        unseenTimes.contains { $0 >= start && $0 <= end }
    }

    private mutating func spoilTap(_ effects: inout [Effect]) {
        if tapStart != nil { cancelWait(&effects) }
    }

    private mutating func setDown(_ down: Bool, _ effects: inout [Effect]) {
        guard down != isDown else { return }
        isDown = down
        effects.append(down ? .press : .release)
    }

    // A lone modifier counts once it is released with nothing pressed in between,
    // so ⌘⇧D can still be recorded as a combination.
    private mutating func record(_ key: KeyEvent, _ effects: inout [Effect]) {
        switch key.kind {
        case .modifiers:
            guard modifierCodes.contains(key.code) else { break }
            if key.code == hotkey.keyCode, !key.modifierDown, pendingModifier != key.code {
                release(&effects)  // held since before recording, and now let go
            } else if key.modifierDown {
                pendingModifier = key.code
            } else if pendingModifier == key.code {
                finish(Hotkey(keyCode: key.code, modifiers: 0, name: key.name()), &effects)
            }
        case .down:
            guard !key.isRepeat else { return effects.append(.swallow) }  // held since before recording
            swallowedRecordedKey = key.code
            let new = key.code == escapeKey ? nil
                : Hotkey(keyCode: key.code, modifiers: key.modifiers, name: key.name())
            finish(new, &effects)
            effects.append(.swallow)
        case .up:
            if key.code == hotkey.keyCode, isDown || waiting {
                release(&effects)
                effects.append(.swallow)
            }
        }
    }

    private mutating func finish(_ key: Hotkey?, _ effects: inout [Effect]) {
        isRecording = false
        pendingModifier = nil
        // A new hotkey ends a press still held. Cancelling leaves it until its own key is let go.
        if key != nil { setDown(false, &effects) }
        cancelWait(&effects)
        effects.append(.recorded(key))
    }
}
