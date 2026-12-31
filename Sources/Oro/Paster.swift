import AppKit
import OroCore

/// Delivers a take's text to the box that had focus when the take started.
/// A plain native field gets it written straight in; anything else gets the
/// clipboard and ⌘V, sent only to that app, with the old clipboard back once
/// the cursor shows it landed. A field with no cursor can't be checked: the text is
/// sent and stays on the clipboard. Whenever it can't deliver, or a check fails,
/// the text stays there too and the outcome says why.
/// Takes finished close together are delivered one at a time, so they never share the clipboard.
final class Paster {
    typealias Outcome = PasteOutcome

    private let poll = Poll(now: { ProcessInfo.processInfo.systemUptime },
                            after: { delay, work in DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() } })

    private var pastes: [() -> Void] = []  // the one pasting now first, then those waiting

    /// Why `text` can't go into `now`, the box focused just before pasting; nil when it can.
    /// The box read at the press may since have turned into a password field.
    static func refusal(of now: Focus?, for target: Focus) -> String? {
        guard let now, now.same(as: target) else { return "Focus moved" }
        return now.secure ? "Password field" : nil
    }

    func deliver(_ text: String, to target: Focus?, stages: Stages = Stages(), done: @escaping (Outcome) -> Void) {
        pastes.append { [weak self] in self?.paste(text, into: target, stages: stages, done: done) }
        if pastes.count == 1 { pastes[0]() }
    }

    private func finished() {
        pastes.removeFirst()
        pastes.first?()
    }

    private func paste(_ text: String, into target: Focus?, stages: Stages, done: @escaping (Outcome) -> Void) {
        stages.begin(.paste)
        let ended = {
            stages.end(.paste)
            stages.end(.pasteConfirm)
        }
        let board = NSPasteboard.general
        var ours: Int?
        // Once Oro has used the clipboard, anything copied since is yours and stays.
        let place = { ours == nil || ours == board.changeCount ? "on the clipboard" : "in History" }
        let keep = { (message: String) in
            let place = place()
            if ours == nil { copyToClipboard(text) }
            ended()
            done(.kept("\(message) · text is \(place)"))
            self.finished()
        }
        // Another app keeps copying: its clipboard is left alone, and the text is in History like every take's.
        let busy = {
            ended()
            done(.kept("Clipboard in use · text is in History"))
            self.finished()
        }
        let begun = Date()
        let succeed = { (outcome: Outcome) in
            log(String(format: "%@ in %.2fs", outcome == .pasted ? "pasted" : "sent unchecked", Date().timeIntervalSince(begun)))
            ended()
            done(outcome)
            self.finished()
        }
        let pasted = { succeed(.pasted) }
        let sent = { succeed(.sent("Sent · also \(place())")) }

        // Without Accessibility, macOS silently drops the ⌘V below, and an update
        // signed differently can leave the switch on but no longer working.
        guard AXIsProcessTrusted() else { return keep("Paste needs Accessibility") }
        guard let target, target.editable else { return keep(Config.LateClick.trigger) }
        guard !target.secure else { return keep("Password field") }

        whenKeysUp { [weak self] released in
            guard let self else { return }
            guard released else { return keep("Keys still held") }
            // Writing takes a moment; text meant for one box never lands in another.
            // Without a readable cursor a direct write can't be checked, so the clipboard is used instead.
            // The box is read again and that live copy is used from here: an app that rebuilt it
            // no longer answers through the copy read when the take started.
            Focus.read({ () -> (box: Focus?, refused: String?, before: Int?, written: Bool) in
                let now = Focus.current()
                if let refused = Self.refusal(of: now, for: target) { return (nil, refused, nil, false) }
                let before = now?.caret
                return (now, nil, before, target.native && before != nil && now?.insert(text) == true)
            }) { [weak self] read in
                guard let self else { return }
                guard let box = read.box else { return keep(read.refused ?? "Focus moved") }
                if read.written, let before = read.before {
                    stages.end(.paste)
                    stages.begin(.pasteConfirm)
                    return confirm(box, reaches: before + text.utf16.count) { landed in
                        landed == true ? pasted() : keep(landed == nil ? "Couldn't confirm the paste" : "Paste didn't land")
                    }
                }
                sendPaste(text, to: box, before: read.before, stages: stages, keep: keep, pasted: pasted, sent: sent, busy: busy, ours: { ours = $0 })
            }
        }
    }

    /// Clipboard and ⌘V, sent only to the target app, for fields that can't be written directly.
    private func sendPaste(_ text: String, to target: Focus, before: Int?, stages: Stages, keep: @escaping (String) -> Void,
                           pasted: @escaping () -> Void, sent: @escaping () -> Void, busy: @escaping () -> Void, ours setOurs: (Int) -> Void) {
        let board = NSPasteboard.general

        // Read just before writing, so anything copied while waiting is what comes back.
        // With no cursor to check, it is never given back, so it isn't read.
        var previous: SavedClipboard?
        if before != nil {
            previous = SavedClipboard(board)
            guard previous != nil else { return busy() }
        }
        copyToClipboard(text)
        let ours = board.changeCount
        setOurs(ours)
        let source = CGEventSource(stateID: .combinedSessionState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: down)  // V
            event?.flags = .maskCommand
            event?.postToPid(target.app)
        }
        stages.end(.paste)
        // A field that doesn't report a cursor can't be checked: say only that it was sent,
        // and give the app as long as a checked paste gets before the next take uses the clipboard.
        guard let before else {
            return DispatchQueue.main.asyncAfter(deadline: .now() + Config.Paste.unchecked) { sent() }
        }
        stages.begin(.pasteConfirm)
        confirm(target, reaches: before + text.utf16.count) { landed in
            guard let landed else { return keep("Couldn't confirm the paste") }
            guard landed else { return keep("Paste didn't land") }
            previous?.restore(to: board, ifStill: ours)
            pasted()
        }
    }

    /// A held modifier turns ⌘V into another shortcut, so wait up to a second for them to come up.
    private func whenKeysUp(_ done: @escaping (Bool) -> Void) {
        let modifiers: CGEventFlags = [.maskShift, .maskControl, .maskAlternate, .maskCommand, .maskSecondaryFn]
        poll.until({ CGEventSource.flagsState(.hidSystemState).intersection(modifiers).isEmpty },
                   every: Config.Paste.keysEvery, for: Config.Paste.keysWait, done: done)
    }

    /// Some apps take a moment to insert, so the cursor is looked at until it lands.
    /// Calls back true when the cursor sits just past the pasted text, false when it never does, nil when it can't be read.
    private func confirm(_ focus: Focus, reaches end: Int, done: @escaping (Bool?) -> Void) {
        poll.cursor(reaches: end, early: Config.Paste.early, every: Config.Paste.step, times: Config.Paste.times,
                    read: { got in Focus.read({ focus.caret }, then: got) }, done: done)
    }
}
