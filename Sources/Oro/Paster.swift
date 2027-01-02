import AppKit
import Carbon.HIToolbox
import OroCore

/// Delivers a take's text to the box that had focus when the take started.
/// A plain native field gets it written straight in; anything else gets the
/// clipboard and ⌘V, sent only when the target app is frontmost, Oro has no key window,
/// and Secure Event Input is off. The old clipboard is restored only after the cursor
/// (or character count delta) confirms the paste landed.
/// Takes finished close together are delivered one at a time, holding the queue until
/// any confirmed restore completes.
final class Paster {
    /// Device-dependent left Command flag (`NX_DEVICELCMDKEYMASK`).
    static let leftCommandDeviceMask: UInt64 = 0x000008
    static let commandVirtualKey: CGKeyCode = 0x37
    static let commandFlags = CGEventFlags(rawValue: CGEventFlags.maskCommand.rawValue | leftCommandDeviceMask)
    static let secureInputMessage = "Secure Input active"

    /// Injectable system seams so every branch can be tested deterministically without live system APIs.
    struct Deps {
        var copyTransient: (String) -> Void = { copyTransientToClipboard($0) }
        var saveClipboard: () -> SavedClipboard? = { SavedClipboard(.general) }
        var restoreClipboard: (SavedClipboard, Int) -> Void = { $0.restore(to: .general, ifStill: $1) }
        var changeCount: () -> Int = { NSPasteboard.general.changeCount }
        var postEvent: (CGEvent) -> Void = { $0.post(tap: .cgSessionEventTap) }
        var findMenuPaste: (Focus) -> AXUIElement? = { $0.findPasteMenuItem() }
        var pressMenuItem: (AXUIElement) -> Focus.MenuPressResult = { Focus.pressMenuItem($0) }
        var keyLookup: () -> CGKeyCode = { Paster.virtualKeyForV() }
        var heldModifiers: () -> CGEventFlags = { CGEventSource.flagsState(.hidSystemState) }
        var frontmostPid: () -> pid_t? = { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        var isSecureInput: () -> Bool = { IsSecureEventInputEnabled() }
        var axTrusted: () -> Bool = { AXIsProcessTrusted() }
        var postEventAccess: () -> Bool = { CGPreflightPostEventAccess() }
        var hasKeyWindow: () -> Bool = { NSApp?.keyWindow != nil }
        var ownPid: pid_t = ProcessInfo.processInfo.processIdentifier
        var currentFocus: () -> Focus? = { Focus.current() }
        var verifyFocus: (Focus) -> Focus = { $0.verifyForPaste() }
        var insertText: (Focus, String) -> Focus.InsertResult = { $0.insertResult($1) }
        var readCaret: (Focus) -> Int? = { $0.caret }
        var readCharCount: (Focus) -> Int? = { $0.charCount }
        var readSelectedTextLength: (Focus) -> Int? = { $0.selectedTextLength }
        var readOffMain: (@escaping () -> Any, @escaping (Any) -> Void) -> Void = { work, done in
            Focus.read(work, then: done)
        }
        var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var after: (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
        }
    }

    private let deps: Deps
    private var pastes: [() -> Void] = []  // the one pasting now first, then those waiting

    private var poll: Poll {
        Poll(now: deps.now, after: deps.after)
    }

    init(deps: Deps = Deps()) {
        self.deps = deps
    }

    /// Why `text` can't go into `now`, the box focused just before pasting; nil when it can.
    /// The box read at the press may since have turned into a password field.
    static func refusal(of now: Focus?, for target: Focus) -> String? {
        guard let now, now.same(as: target) else { return "Focus moved" }
        return now.secure == .yes ? "Password field" : nil
    }

    /// Resolves the virtual key code for `'v'` with Command held using the active keyboard layout.
    /// Must be called on the main thread. Falls back to `9` (`kVK_ANSI_V`).
    static func virtualKeyForV() -> CGKeyCode {
        let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue()
            ?? TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
        guard let source,
              let rawLayout = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
            return 9
        }
        let layoutData = Unmanaged<CFData>.fromOpaque(rawLayout).takeUnretainedValue()
        guard let bytes = CFDataGetBytePtr(layoutData) else { return 9 }
        let layoutPtr = UnsafeRawPointer(bytes).assumingMemoryBound(to: UCKeyboardLayout.self)
        let modifiers = UInt32(cmdKey >> 8)
        let keyboardType = UInt32(LMGetKbdType())
        for code: UInt16 in 0..<128 {
            var deadKeyState: UInt32 = 0
            var chars = [UniChar](repeating: 0, count: 4)
            var actualLength = 0
            let status = UCKeyTranslate(
                layoutPtr,
                code,
                UInt16(kUCKeyActionDown),
                modifiers,
                keyboardType,
                OptionBits(kUCKeyTranslateNoDeadKeysMask),
                &deadKeyState,
                chars.count,
                &actualLength,
                &chars
            )
            if status == noErr, actualLength > 0 {
                let s = String(utf16CodeUnits: chars, count: actualLength).lowercased()
                if s == "v" { return code }
            }
        }
        return 9
    }

    func deliver(_ text: String, to target: Focus?, targetPid: pid_t? = nil, stages: Stages = Stages(),
                 done: @escaping (PasteOutcome) -> Void) {
        pastes.append { [weak self] in
            self?.paste(text, into: target, targetPid: targetPid ?? target?.app, stages: stages, done: done)
        }
        if pastes.count == 1 { pastes[0]() }
    }

    private func finished() {
        pastes.removeFirst()
        pastes.first?()
    }

    /// Runtime OS guard checked immediately before `insert(text)`, `AXPress`, `cmdDown`, and `vDown`.
    private func osGuardRefusal(targetPid: pid_t) -> String? {
        if deps.isSecureInput() { return Self.secureInputMessage }
        if deps.hasKeyWindow() { return "Focus moved" }
        if deps.frontmostPid() != targetPid { return "Focus moved" }
        return nil
    }

    private func paste(_ text: String, into target: Focus?, targetPid: pid_t?, stages: Stages,
                       done: @escaping (PasteOutcome) -> Void) {
        stages.begin(.paste)
        let ended = {
            stages.end(.paste)
            stages.end(.pasteConfirm)
        }
        var ours: Int?
        var pastePath = "none"
        var sameRefusalReason = "none"
        var focusError = "none"
        var caretLog = "n/a"

        // Once Oro has used the clipboard, anything copied since is yours and stays.
        let place = { ours == nil || ours == self.deps.changeCount() ? "on the clipboard" : "in History" }
        let logResult = { (outcome: String) in
            let secIn = self.deps.isSecureInput()
            let postAccess = self.deps.postEventAccess()
            log("paste \(outcome) pastePath=\(pastePath) secureInput=\(secIn) postEventAccess=\(postAccess) focusError=\(focusError) sameRefusalReason=\(sameRefusalReason) caret=\(caretLog)")
        }
        let keep = { (message: String) in
            let loc = place()
            if ours == nil { self.deps.copyTransient(text); ours = self.deps.changeCount() }
            let msg = "\(message) · text is \(loc)"
            logResult("kept(\(message))")
            ended()
            done(.kept(msg))
            self.finished()
        }
        let busy = {
            logResult("busy")
            ended()
            done(.kept("Clipboard in use · text is in History"))
            self.finished()
        }
        let begun = deps.now()
        let succeed = { (outcome: PasteOutcome) in
            let elapsed = self.deps.now() - begun
            logResult(String(format: "%@ in %.2fs", outcome == .pasted ? "pasted" : "sent_unchecked", elapsed))
            ended()
            done(outcome)
            self.finished()
        }
        let pasted = { succeed(.pasted) }
        let sent = { succeed(.sent("Sent · also \(place())")) }

        // 1. Secure Input check first: never paste while active.
        if deps.isSecureInput() {
            pastePath = "blocked_secure_input"
            return keep(Self.secureInputMessage)
        }

        // 2. Target validation (Finder desktop / Oro own window / nil -> Late Click).
        guard let target, let pinnedPid = targetPid, !target.isFinderDesktop, target.app != deps.ownPid else {
            pastePath = "no_target"
            return keep(Config.LateClick.trigger)
        }
        focusError = target.focusError.map { String($0.rawValue) } ?? "none"

        // 3. Target x secure outcome matrix.
        if target.secure == .yes {
            pastePath = "refused_password"
            return keep("Password field")
        }
        if target.isFallback {
            // App fallback with .no or .unknown: unchecked ⌘V only when !IsSecureEventInputEnabled().
            if !deps.axTrusted() {
                pastePath = "missing_ax"
                return keep("Paste needs Accessibility")
            }
        } else if target.editable {
            if target.secure == .unknown {
                pastePath = "editable_unknown_secure"
                return keep(Config.LateClick.trigger)
            }
            if !deps.axTrusted() {
                pastePath = "missing_ax"
                return keep("Paste needs Accessibility")
            }
        } else {
            // Non-editable AX element.
            if target.secure == .unknown {
                pastePath = "noneditable_unknown_secure"
                return keep(Config.LateClick.trigger)
            }
            if !deps.axTrusted() {
                pastePath = "missing_ax"
                return keep("Paste needs Accessibility")
            }
        }

        // 4. Oro key-window and pinned PID guard.
        if let reason = osGuardRefusal(targetPid: pinnedPid) {
            pastePath = "guard_failed"
            return keep(reason)
        }

        // Bounded main-thread pre-snapshot (`P0-5`) before waiting on keys/AX.
        var earlySnapshot: SavedClipboard?
        if target.editable && target.secure == .no && !target.isFallback {
            earlySnapshot = deps.saveClipboard()
        }

        whenKeysUp { [weak self] released in
            guard let self else { return }
            guard released else {
                pastePath = "keys_held"
                return keep("Keys still held")
            }
            if let reason = self.osGuardRefusal(targetPid: pinnedPid) {
                pastePath = "guard_after_keys"
                return keep(reason)
            }

            struct Recheck {
                var box: Focus?
                var refused: String?
                var sameReason = "none"
                var beforeCaret: Int?
                var beforeChars: Int?
                var selectedLen: Int?
                var insertOutcome: Focus.InsertResult = .rejected
            }

            let isNativeCandidate = target.native && target.secure == .no && !target.isFallback
            // Capture NSApp.keyWindow on the main thread; never read AppKit state inside readOffMain.
            let hadKeyWindow = self.deps.hasKeyWindow()
            let deps = self.deps
            deps.readOffMain({ () -> Any in
                let live = deps.currentFocus()
                let now: Focus?
                if let live {
                    // Use lightweight P0-4 verify if we're checking the same element; otherwise full live read.
                    now = live.same(as: target) ? deps.verifyFocus(live) : live
                } else {
                    now = nil
                }
                guard let now else { return Recheck(refused: "Focus moved", sameReason: "nil_focus") }
                if let reason = now.sameReason(as: target) { return Recheck(refused: "Focus moved", sameReason: reason) }
                if now.app != pinnedPid { return Recheck(refused: "Focus moved", sameReason: "pid_mismatch") }
                if now.isFinderDesktop || now.app == deps.ownPid { return Recheck(refused: Config.LateClick.trigger, sameReason: "own_or_desktop") }
                if now.secure == .yes { return Recheck(refused: "Password field", sameReason: "became_secure") }
                if now.editable && now.secure == .unknown { return Recheck(refused: Config.LateClick.trigger, sameReason: "became_unknown_secure") }
                if !now.editable && !now.isFallback && now.secure == .unknown { return Recheck(refused: Config.LateClick.trigger, sameReason: "became_unknown_secure") }

                let beforeCaret = now.isFallback ? nil : deps.readCaret(now)
                let beforeChars = beforeCaret == nil && !now.isFallback ? deps.readCharCount(now) : nil
                let selectedLen = beforeChars != nil ? deps.readSelectedTextLength(now) : nil

                var insertOutcome: Focus.InsertResult = .rejected
                if isNativeCandidate && beforeCaret != nil {
                    // Final guard check before direct AX insert (using main-thread snapshot for key window).
                    if deps.isSecureInput() { return Recheck(refused: Self.secureInputMessage, sameReason: "secure_input") }
                    if hadKeyWindow { return Recheck(refused: "Focus moved", sameReason: "key_window") }
                    if deps.frontmostPid() != pinnedPid { return Recheck(refused: "Focus moved", sameReason: "frontmost_mismatch") }
                    insertOutcome = deps.insertText(now, text)
                }
                return Recheck(box: now, beforeCaret: beforeCaret, beforeChars: beforeChars, selectedLen: selectedLen, insertOutcome: insertOutcome)
            }) { [weak self] raw in
                guard let self else { return }
                let read = raw as! Recheck
                sameRefusalReason = read.sameReason
                if let err = read.box?.focusError { focusError = String(err.rawValue) }
                guard let box = read.box else {
                    pastePath = "refused_recheck"
                    return keep(read.refused ?? "Focus moved")
                }

                // Direct AX insertion result.
                if isNativeCandidate && read.beforeCaret != nil {
                    switch read.insertOutcome {
                    case .inserted:
                        pastePath = "ax_direct"
                        stages.end(.paste)
                        stages.begin(.pasteConfirm)
                        let before = read.beforeCaret!
                        return self.confirmCaret(box, before: before, count: text.utf16.count,
                                                 early: Config.Paste.directEarly,
                                                 caretLog: { caretLog = $0 }) { landed in
                            landed == true ? pasted() : keep(landed == nil ? "Couldn't confirm the paste" : "Paste didn't land")
                        }
                    case .timeout:
                        // Never fall back to ⌘V on AX timeout — risk of double paste.
                        pastePath = "ax_direct_timeout"
                        return keep("Couldn't confirm the paste")
                    case .rejected:
                        break  // Definite rejection: fall through to ⌘V / AXMenuBar.
                    }
                }

                // Determine confirmation mode.
                let confirmMode: ConfirmMode
                if let before = read.beforeCaret {
                    confirmMode = .caret(before: before)
                } else if let beforeChars = read.beforeChars, let selectedLen = read.selectedLen,
                          Poll.charCountMatches(before: beforeChars, after: beforeChars, count: text.utf16.count, selectedLength: selectedLen) != nil {
                    confirmMode = .charCount(before: beforeChars, selectedLength: selectedLen)
                } else {
                    confirmMode = .unchecked
                }

                // Recheck OS guards (including main-thread key window) after off-main AX recheck.
                if let reason = self.osGuardRefusal(targetPid: pinnedPid) {
                    pastePath = box.hasUnreadableWindowAndTitle ? "fallback_guard_failed" : "guard_after_recheck"
                    return keep(reason)
                }

                // Choose AXMenuBar "⌘V" instead of CGEvent ⌘V ONLY when CGPreflightPostEventAccess() == false.
                if !self.deps.postEventAccess() {
                    pastePath = "ax_menubar"
                    return self.sendViaMenuBar(text, to: box, targetPid: pinnedPid, confirmMode: confirmMode,
                                               earlySnapshot: earlySnapshot, stages: stages,
                                               keep: keep, pasted: pasted, sent: sent, busy: busy,
                                               ours: { ours = $0 }, caretLog: { caretLog = $0 })
                }

                pastePath = "cgevent_cmd_v"
                self.sendPaste(text, to: box, targetPid: pinnedPid, confirmMode: confirmMode,
                               earlySnapshot: earlySnapshot, stages: stages,
                               keep: keep, pasted: pasted, sent: sent, busy: busy,
                               ours: { ours = $0 }, caretLog: { caretLog = $0 })
            }
        }
    }

    private enum ConfirmMode {
        case caret(before: Int)
        case charCount(before: Int, selectedLength: Int)
        case unchecked
    }

    /// Prepares the clipboard (using bounded pre-snapshot when checking landing, retaking if changed).
    /// Returns `(savedSnapshot, ourChangeCount)` or nil if clipboard is busy.
    private func prepareClipboard(_ text: String, needsSnapshot: Bool, earlySnapshot: SavedClipboard?) -> (SavedClipboard?, Int)? {
        var previous: SavedClipboard?
        if needsSnapshot {
            if let early = earlySnapshot, early.snapshotChangeCount == deps.changeCount() {
                previous = early
            } else {
                previous = deps.saveClipboard()
                guard previous != nil else { return nil }
            }
        }
        deps.copyTransient(text)
        return (previous, deps.changeCount())
    }

    private func finishConfirmation(_ text: String, target: Focus, confirmMode: ConfirmMode,
                                    previous: SavedClipboard?, ours: Int, stages: Stages,
                                    keep: @escaping (String) -> Void, pasted: @escaping () -> Void,
                                    sent: @escaping () -> Void, caretLog: @escaping (String) -> Void) {
        stages.end(.paste)
        switch confirmMode {
        case .unchecked:
            deps.after(Config.Paste.unchecked) { sent() }
        case .caret(let before):
            stages.begin(.pasteConfirm)
            confirmCaret(target, before: before, count: text.utf16.count, caretLog: caretLog) { [weak self] landed in
                guard let self else { return }
                guard let landed else { return keep("Couldn't confirm the paste") }
                guard landed else { return keep("Paste didn't land") }
                // Restore ONLY after confirmed landing, waiting 80ms cushion and holding the queue until complete.
                self.deps.after(Config.Paste.restoreCushion) {
                    if let previous, self.deps.changeCount() == ours {
                        self.deps.restoreClipboard(previous, ours)
                    }
                    pasted()
                }
            }
        case .charCount(let before, let selectedLength):
            stages.begin(.pasteConfirm)
            confirmCharCount(target, before: before, count: text.utf16.count, selectedLength: selectedLength, caretLog: caretLog) { [weak self] landed in
                guard let self else { return }
                guard let landed else { return keep("Couldn't confirm the paste") }
                guard landed else { return keep("Paste didn't land") }
                self.deps.after(Config.Paste.restoreCushion) {
                    if let previous, self.deps.changeCount() == ours {
                        self.deps.restoreClipboard(previous, ours)
                    }
                    pasted()
                }
            }
        }
    }

    private struct MenuItemBox { let item: AXUIElement? }

    private func sendViaMenuBar(_ text: String, to target: Focus, targetPid: pid_t, confirmMode: ConfirmMode,
                                earlySnapshot: SavedClipboard?, stages: Stages,
                                keep: @escaping (String) -> Void, pasted: @escaping () -> Void,
                                sent: @escaping () -> Void, busy: @escaping () -> Void,
                                ours setOurs: @escaping (Int) -> Void, caretLog: @escaping (String) -> Void) {
        if let reason = osGuardRefusal(targetPid: targetPid) { return keep(reason) }
        let needsSnapshot: Bool
        if case .unchecked = confirmMode { needsSnapshot = false } else { needsSnapshot = true }
        guard let (previous, ours) = prepareClipboard(text, needsSnapshot: needsSnapshot, earlySnapshot: earlySnapshot) else {
            return busy()
        }
        setOurs(ours)
        deps.after(Config.Paste.postCopyDelay) { [weak self] in
            guard let self else { return }
            if let reason = self.osGuardRefusal(targetPid: targetPid) { return keep(reason) }
            let deps = self.deps
            deps.readOffMain({ MenuItemBox(item: deps.findMenuPaste(target)) }) { [weak self] raw in
                guard let self else { return }
                let found = raw as! MenuItemBox
                guard let item = found.item else { return keep("Couldn't paste via menu") }
                // Recheck OS guards on the main thread right before AXPress.
                if let reason = self.osGuardRefusal(targetPid: targetPid) { return keep(reason) }
                switch self.deps.pressMenuItem(item) {
                case .pressed:
                    self.finishConfirmation(text, target: target, confirmMode: confirmMode, previous: previous,
                                            ours: ours, stages: stages, keep: keep, pasted: pasted, sent: sent, caretLog: caretLog)
                case .unknown:
                    sent()
                case .rejected:
                    keep("Couldn't paste via menu")
                }
            }
        }
    }

    /// Clipboard and async `CGEvent` ⌘V sequence posted to `.cgSessionEventTap`.
    private func sendPaste(_ text: String, to target: Focus, targetPid: pid_t, confirmMode: ConfirmMode,
                           earlySnapshot: SavedClipboard?, stages: Stages,
                           keep: @escaping (String) -> Void, pasted: @escaping () -> Void,
                           sent: @escaping () -> Void, busy: @escaping () -> Void,
                           ours setOurs: @escaping (Int) -> Void, caretLog: @escaping (String) -> Void) {
        let needsSnapshot: Bool
        if case .unchecked = confirmMode { needsSnapshot = false } else { needsSnapshot = true }
        guard let (previous, ours) = prepareClipboard(text, needsSnapshot: needsSnapshot, earlySnapshot: earlySnapshot) else {
            return busy()
        }
        setOurs(ours)
        let vKey = deps.keyLookup()
        let source = CGEventSource(stateID: .privateState)

        func makeEvent(key: CGKeyCode, down: Bool, flags: CGEventFlags) -> CGEvent? {
            guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return nil }
            if key == Self.commandVirtualKey { event.type = .flagsChanged }
            event.flags = flags
            event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            event.setIntegerValueField(.eventSourceUserData, value: HotkeyListener.syntheticEventTag)
            return event
        }

        // Step A: 25 ms post-copy delay.
        deps.after(Config.Paste.postCopyDelay) { [weak self] in
            guard let self else { return }
            if let reason = self.osGuardRefusal(targetPid: targetPid) { return keep(reason) }
            guard let cmdDown = makeEvent(key: Self.commandVirtualKey, down: true, flags: Self.commandFlags) else {
                return keep("Couldn't send paste")
            }
            self.deps.postEvent(cmdDown)

            // Step B: 5 ms -> check guard -> vDown (always send cmdUp if guard fails!).
            self.deps.after(Config.Paste.cmdDownToVDown) { [weak self] in
                guard let self else { return }
                if let reason = self.osGuardRefusal(targetPid: targetPid) {
                    if let cmdUp = makeEvent(key: Self.commandVirtualKey, down: false, flags: []) {
                        self.deps.postEvent(cmdUp)
                    }
                    return keep(reason)
                }
                if let vDown = makeEvent(key: vKey, down: true, flags: Self.commandFlags) {
                    self.deps.postEvent(vDown)
                }

                // Step C: 10 ms -> vUp.
                self.deps.after(Config.Paste.vDownToVUp) { [weak self] in
                    guard let self else { return }
                    if let vUp = makeEvent(key: vKey, down: false, flags: Self.commandFlags) {
                        self.deps.postEvent(vUp)
                    }

                    // Step D: 5 ms -> cmdUp (Command flag cleared).
                    self.deps.after(Config.Paste.vUpToCmdUp) { [weak self] in
                        guard let self else { return }
                        if let cmdUp = makeEvent(key: Self.commandVirtualKey, down: false, flags: []) {
                            self.deps.postEvent(cmdUp)
                        }
                        self.finishConfirmation(text, target: target, confirmMode: confirmMode, previous: previous,
                                                ours: ours, stages: stages, keep: keep, pasted: pasted, sent: sent, caretLog: caretLog)
                    }
                }
            }
        }
    }

    /// Waits for held modifiers to release: `.maskSecondaryFn` is capped at 150 ms, others at 1 s.
    private func whenKeysUp(_ done: @escaping (Bool) -> Void) {
        let otherModifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand]
        let start = deps.now()
        poll.until({ [weak self] in
            guard let self else { return true }
            let held = self.deps.heldModifiers()
            if !held.intersection(otherModifiers).isEmpty { return false }
            if held.contains(.maskSecondaryFn) {
                return (self.deps.now() - start) >= Config.Paste.fnKeysWait
            }
            return true
        }, every: Config.Paste.keysEvery, for: Config.Paste.keysWait, done: done)
    }

    private func confirmCaret(_ focus: Focus, before: Int, count: Int,
                              early: [TimeInterval] = Config.Paste.early,
                              caretLog: @escaping (String) -> Void, done: @escaping (Bool?) -> Void) {
        let expected = before + count
        let slack = Poll.cursorSlack(count: count)
        var lastAfter: Int?
        let deps = self.deps
        poll.cursor(reaches: expected, tolerance: slack, early: early, every: Config.Paste.step, times: Config.Paste.times,
                    read: { got in
                        deps.readOffMain({ deps.readCaret(focus) as Any }) { raw in
                            let after = raw as? Int
                            lastAfter = after
                            got(after)
                        }
                    }, done: { landed in
                        caretLog("\(before)->\(lastAfter.map(String.init) ?? "nil")")
                        done(landed)
                    })
    }

    private func confirmCharCount(_ focus: Focus, before: Int, count: Int, selectedLength: Int,
                                  caretLog: @escaping (String) -> Void, done: @escaping (Bool?) -> Void) {
        let expected = before + (count - selectedLength)
        var lastAfter: Int?
        let deps = self.deps
        poll.cursor(reaches: expected, tolerance: 0, early: Config.Paste.early, every: Config.Paste.step, times: Config.Paste.times,
                    read: { got in
                        deps.readOffMain({ deps.readCharCount(focus) as Any }) { raw in
                            let after = raw as? Int
                            lastAfter = after
                            got(after)
                        }
                    }, done: { landed in
                        caretLog("chars:\(before)->\(lastAfter.map(String.init) ?? "nil")")
                        done(landed)
                    })
    }
}
