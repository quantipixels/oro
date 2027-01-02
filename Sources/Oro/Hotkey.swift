import AppKit
import OroCore

/// `flag` is shared by both sides of a key; `device` is one side's own bit, `twin` the other's (`NX_DEVICE…KEYMASK`).
let modifierKeys: [UInt16: (flag: CGEventFlags, device: UInt64, twin: UInt64, name: String)] = [
    54: (.maskCommand, 0x10, 0x08, "Right ⌘"), 55: (.maskCommand, 0x08, 0x10, "Left ⌘"),
    56: (.maskShift, 0x02, 0x04, "Left ⇧"), 60: (.maskShift, 0x04, 0x02, "Right ⇧"),
    58: (.maskAlternate, 0x20, 0x40, "Left ⌥"), 61: (.maskAlternate, 0x40, 0x20, "Right ⌥"),
    59: (.maskControl, 0x01, 0x2000, "Left ⌃"), 62: (.maskControl, 0x2000, 0x01, "Right ⌃"),
    63: (.maskSecondaryFn, 0, 0, "fn"),
]
let comboFlags: CGEventFlags = [.maskControl, .maskAlternate, .maskShift, .maskCommand]
let functionKeys: [UInt16: String] = [
    122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6",
    98: "F7", 100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12", 49: "Space",
]

/// Clicks, drags, scrolls, and system-defined events (`NX_SYSDEFINED`: volume, brightness and media keys).
let watchedTypes: [CGEventType] = [
    .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp, .rightMouseDragged,
    .otherMouseDown, .otherMouseUp, .otherMouseDragged, .scrollWheel, CGEventType(rawValue: 14)!,
]
/// `NX_SUBTYPE_AUX_CONTROL_BUTTONS`: the system-defined events that are keys. Others tell of Sticky Keys, sleep and the like.
private let mediaKeySubtype: Int16 = 8
/// In nanoseconds, like an event's timestamp. Shorter than a press, so a key already let go is not read as news.
private let lateKeyDown: UInt64 = 50_000_000

/// Watches every key press through one event tap, so it sees lone modifier keys and
/// can swallow a normal-key hotkey before it reaches the focused app. A second tap only
/// listens to `watchedTypes`, to tell a toggle tap from a modifier used with the mouse
/// without ever holding up a click. It stays on: switching it on at key down could miss
/// a click made straight after.
///
/// The hotkey counts once it has been held for `delay` seconds, so the key keeps its
/// usual job: a quick tap, or a modifier used with another key, goes through as normal.
/// A tapped normal key is replayed to the focused app. In toggle mode a clean tap of a
/// lone modifier is what counts, however long it lasted.
///
/// The rules live in `HotkeyMachine`; this owns the taps and the delay timer, and does what the rules say.
final class HotkeyListener {
    var hotkey: Hotkey {
        get { machine.hotkey }
        set {
            machine.hotkey = newValue
            if tap != nil { keepWatching() }
        }
    }
    var delay: TimeInterval {
        get { machine.delay }
        set { machine.delay = newValue }
    }
    /// Changing the mode ends any press, through the callbacks.
    func setToggle(_ toggle: Bool) {
        perform(machine.handle(.mode(toggle: toggle)))
        if tap != nil { keepWatching() }
    }
    /// The key went down and may start a press. Followed by `onPress` if it is held through the delay
    /// (a toggle tap: released cleanly), or by `onAbandon` if not.
    var onTouch: () -> Void = {}
    var onAbandon: () -> Void = {}
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// The held modifier was used with another key after all, so the press doesn't count.
    var onCancel: () -> Void = {}
    /// Escape was pressed. Returns true if it was used, which keeps it from the focused app.
    var onEscape: () -> Bool = { false }
    /// The time of the key event being handled, in seconds since startup; nil outside one.
    var eventTime: TimeInterval? { handling.flatMap { NSEvent(cgEvent: $0)?.timestamp } }
    private var handling: CGEvent?
    /// Whether a key is physically down. Tests replace it.
    var isKeyDown: (UInt16) -> Bool = physicallyDown
    /// The hotkey, if `isKeyDown` saw it down at its latest key down. Otherwise it is not trusted to be up.
    private var readableKey: UInt16?
    private var machine: HotkeyMachine
    private var recorder: ((Hotkey?) -> Void)?
    private var waiting: DispatchWorkItem?
    private var heldKey: CGEvent?
    private var tap: CFMachPort?
    private var watcher: CFMachPort?
    private var watcherFailed = false  // said once, until it is back
    /// Makes an event tap, on the main run loop. Tests replace this, `isEnabled`, `switchOn` and `report`.
    var makeTap = makeEventTap
    var isEnabled: (CFMachPort) -> Bool = { CFMachPortIsValid($0) && CGEvent.tapIsEnabled(tap: $0) }
    var switchOn: (CFMachPort) -> Void = { CGEvent.tapEnable(tap: $0, enable: true) }
    var report: (String) -> Void = log
    static let syntheticEventTag: Int64 = 0x0D0  // marks synthetic events Oro sends, so the tap lets them through

    init(hotkey: Hotkey) {
        machine = HotkeyMachine(hotkey: hotkey, modifierCodes: Set(modifierKeys.keys), delay: 0.3)
    }

    /// The tap exists and macOS has not switched it off.
    var isRunning: Bool { tap.map(isEnabled) ?? false }
    /// The click/scroll watcher is only needed for lone-modifier toggle mode.
    private var needsWatcher: Bool { machine.isToggle && modifierKeys[machine.hotkey.keyCode] != nil }
    /// The listening tap is there when needed, or not required in the current mode.
    var isWatching: Bool { needsWatcher ? (watcher.map(isEnabled) ?? false) : true }

    /// Removes a dead tap, so `start()` can make a fresh one without leaving two.
    func stop() {
        for port in [tap, watcher].compactMap({ $0 }) {
            CGEvent.tapEnable(tap: port, enable: false)
            CFMachPortInvalidate(port)  // takes its run loop source with it
        }
        tap = nil
        watcher = nil
    }

    /// Needs Accessibility; returns false until it is granted. Call again to repair the listening tap.
    func start() -> Bool {
        if isRunning {
            keepWatching()
            return true
        }
        stop()
        guard let tap = makeTap(.defaultTap, [.keyDown, .keyUp, .flagsChanged], { _, type, event, info in
            Unmanaged<HotkeyListener>.fromOpaque(info!).takeUnretainedValue().handle(type, event)
        }, Unmanaged.passUnretained(self).toOpaque()) else { return false }
        self.tap = tap
        keepWatching()
        catchUp()
        return true
    }

    /// Makes both taps afresh, even ones that say they are on: after sleep such a tap may hear nothing.
    /// A press in progress carries on, unless its key was let go meanwhile.
    @discardableResult
    func restart() -> Bool {
        stop()
        return start()
    }

    /// Without the listening tap the hotkey still works, but a modifier used with the mouse can count as a toggle tap.
    /// Nothing here touches the machine, so a press in progress carries on.
    private func keepWatching() {
        guard needsWatcher else {
            if let watcher {
                CGEvent.tapEnable(tap: watcher, enable: false)
                CFMachPortInvalidate(watcher)
                self.watcher = nil
            }
            noteWatching(true)
            return
        }
        if let watcher {
            // A tap only switched off is switched back on, so that its callback still hears of the gap.
            if !isEnabled(watcher), CFMachPortIsValid(watcher) { switchOn(watcher) }
            if isEnabled(watcher) { return noteWatching(true) }
            noteWatching(false)
            CFMachPortInvalidate(watcher)
        }
        watcher = makeTap(.listenOnly, watchedTypes, { _, type, event, info in
            Unmanaged<HotkeyListener>.fromOpaque(info!).takeUnretainedValue().watch(type, event)
            return Unmanaged.passUnretained(event)
        }, Unmanaged.passUnretained(self).toOpaque())
        noteWatching(isWatching)
    }

    private func noteWatching(_ watching: Bool) {
        guard watching == watcherFailed else { return }
        watcherFailed = !watching
        report(watching ? "The click watcher is back."
            : "The click watcher is not running, so ⌥-click can start dictation in toggle mode. Trying again.")
    }

    /// The next key pressed becomes the hotkey. Esc cancels and passes nil.
    func record(_ done: @escaping (Hotkey?) -> Void) {
        recorder = done
        machine.record()
    }

    /// Stops waiting for a new hotkey without changing the current one.
    func cancelRecording() {
        recorder = nil
        machine.cancelRecording()
    }

    /// What the listening tap saw.
    func watch(_ type: CGEventType, _ event: CGEvent) {
        // A page still gliding after a scroll says nothing about the key.
        if type == .scrollWheel, event.getIntegerValueField(.scrollWheelEventMomentumPhase) != 0 { return }
        if type.rawValue == 14, NSEvent(cgEvent: event)?.subtype.rawValue != mediaKeySubtype { return }
        var time = event.timestamp
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let watcher { CGEvent.tapEnable(tap: watcher, enable: true) }
            time = 0  // what went by is unknown, so a tap in progress doesn't count
        }
        perform(machine.handle(.unseen(at: time)))
    }

    func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            let cause = type == .tapDisabledByTimeout ? "a timeout" : "user input"
            report("macOS switched the hotkey tap off (\(cause)). Switching it back on.")
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            catchUp()
            return pass
        }
        if event.getIntegerValueField(.eventSourceUserData) == Self.syntheticEventTag { return pass }
        handling = event
        defer { handling = nil }
        let kind: HotkeyMachine.KeyEvent.Kind
        switch type {
        case .keyDown: kind = .down
        case .keyUp: kind = .up
        case .flagsChanged: kind = .modifiers
        default: return pass
        }
        let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
        let flags = event.flags.intersection(comboFlags)
        let modifier = modifierKeys[code]
        let all = event.flags.rawValue
        // Some keyboards and software set neither side's bit; then the shared flag is all there is.
        let down = modifier.map {
            all & ($0.device | $0.twin) == 0 ? event.flags.contains($0.flag) : all & $0.device != 0
        } ?? false
        let othersHeld = modifier.map {
            !event.flags.intersection(comboFlags.union(.maskSecondaryFn)).subtracting($0.flag).isEmpty
                || all & $0.twin != 0
        } ?? false
        // An event made by software may carry no time; it is taken as happening now.
        let now = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
        let time = event.timestamp == 0 ? now : event.timestamp
        let key = HotkeyMachine.KeyEvent(
            kind: kind, code: code, modifiers: flags.rawValue, modifierDown: down,
            isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0,
            othersHeld: othersHeld, time: time,
            // Asked for only while recording a new hotkey.
            name: { kind == .modifiers ? modifierKeys[code]?.name ?? "" : symbols(flags) + keyName(code, event) })
        // Read afresh each time: a remapper or another keyboard may hold a key the HID state doesn't show.
        // A key down handled late says nothing either way: the key may well be up again by now.
        if code == hotkey.keyCode, kind == .down || down {
            if isKeyDown(code) {
                readableKey = code
            } else if now <= time || now - time < lateKeyDown {
                readableKey = nil
            }
        }
        var effects = machine.handle(.key(key))
        // Asked outside the machine, so whatever Escape ends may safely use the listener.
        if effects.last == .askEscape {
            perform(Array(effects.dropLast()))
            let taken = onEscape()
            effects = machine.handle(.escapeAnswered(key, taken: taken))
        }
        perform(effects, event)
        return effects.contains(.swallow) ? nil : pass
    }

    /// Ends a press whose release went by while the tap was off.
    private func catchUp() {
        let code = hotkey.keyCode
        perform(machine.handle(.tapRestored(hotkeyDown: readableKey != code || isKeyDown(code))))
    }

    private func perform(_ effects: [HotkeyMachine.Effect], _ event: CGEvent? = nil) {
        let done = recorder  // taken first: `onAbandon` may start another recording
        for effect in effects {
            switch effect {
            case .swallow, .askEscape: break  // the tap callback's answer, given by `handle`
            case .touch:
                onTouch()
                perform(machine.handle(.touched))
            case .abandon: onAbandon()
            case .press: onPress()
            case .release: onRelease()
            case .cancel: onCancel()
            case .startDelay(let delay):
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.waiting = nil
                    self.perform(self.machine.handle(.delayElapsed))
                }
                waiting?.cancel()
                waiting = item
                DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
            case .cancelDelay:
                waiting?.cancel()
                waiting = nil
            case .holdKey: heldKey = event?.copy()
            case .replay: replay(heldKey, event?.copy())
            case .recorded(let key):
                if !machine.isRecording { recorder = nil }
                if let key { hotkey = key }
                done?(key)
            }
        }
    }

    /// Sends a tapped key on to the focused app, as if Oro had not been listening.
    private func replay(_ events: CGEvent?...) {
        let events = events.compactMap { $0 }
        DispatchQueue.main.async {
            for event in events {
                event.setIntegerValueField(.eventSourceUserData, value: Self.syntheticEventTag)
                event.post(tap: .cgSessionEventTap)
            }
        }
    }
}

private func makeEventTap(_ options: CGEventTapOptions, _ types: [CGEventType], _ callback: CGEventTapCallBack,
                          _ info: UnsafeMutableRawPointer) -> CFMachPort? {
    guard let port = CGEvent.tapCreate(
        tap: .cgSessionEventTap, place: .headInsertEventTap, options: options,
        eventsOfInterest: types.reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) },
        callback: callback, userInfo: info
    ) else { return nil }
    CFRunLoopAddSource(CFRunLoopGetMain(), CFMachPortCreateRunLoopSource(nil, port, 0), .commonModes)
    return port
}

/// The HID state sits below the event tap, so swallowing a key shouldn't hide it. fn is also looked for in
/// the flags, and either sign counts, so a doubtful reading leaves a held key alone.
private func physicallyDown(_ code: UInt16) -> Bool {
    CGEventSource.keyState(.hidSystemState, key: code)
        || code == Hotkey.fn.keyCode && CGEventSource.flagsState(.hidSystemState).contains(.maskSecondaryFn)
}

private func symbols(_ flags: CGEventFlags) -> String {
    [(CGEventFlags.maskControl, "⌃"), (.maskAlternate, "⌥"), (.maskShift, "⇧"), (.maskCommand, "⌘")]
        .filter { flags.contains($0.0) }.map(\.1).joined()
}

private func keyName(_ code: UInt16, _ event: CGEvent) -> String {
    if let name = functionKeys[code] { return name }
    let typed = NSEvent(cgEvent: event)?.charactersIgnoringModifiers?.uppercased() ?? ""
    return typed.isEmpty ? "Key \(code)" : typed
}
