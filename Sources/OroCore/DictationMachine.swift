/// Names a take. The shell keeps what belongs to it (audio, target, signposts) under this.
public typealias TakeID = Int

/// What Oro does from the hotkey going down until the text is delivered. It holds no audio, UI or clock:
/// the shell sends it what happened and performs the effects it returns, in order.
///
/// A take goes: captured (key down) → listening → tail (released, still recording) → written → delivered.
/// Takes are written one at a time and delivered, both in the order they were spoken.
public struct DictationMachine: Sendable {
    /// Whether the speech model can write: on its way while loading or downloading; failed when
    /// a downloaded model didn't load; missing when nothing is on its way.
    public enum Model: Equatable, Sendable {
        case ready, loading, failed, missing
    }

    /// What the pill shows when no message and no listening has it.
    public enum Pill: Equatable, Sendable {
        case hidden, writing, loading
        /// A released take is still recording, and there is no model to write it.
        case keeping
    }

    /// Settings and permissions are read by the shell when the event happens.
    public enum Event: Equatable, Sendable {
        /// The hotkey went down, before it counts: before the hold delay, or a toggle tap's release.
        case keyDown(micAllowed: Bool)
        /// The press never counted: let go too soon, or the key was used for something else.
        case keyAbandoned
        case pressed(toggle: Bool, micAllowed: Bool)
        case model(Model)
        case released(hold: Bool)
        /// The held modifier turned into a shortcut after the delay.
        case shortcut(hold: Bool)
        case escape
        case tailElapsed(TakeID)
        /// The microphone has closed after a take's tail, so all its audio is in.
        case microphoneClosed(TakeID)
        case microphoneFailed(TakeID)
        /// The take is heard through another microphone than the last one, or than the chosen one.
        case microphoneSwitched(TakeID, String)
        case transcribed(TakeID, Transcript)
        /// A read of the focused box answered; `editable` when it found one that takes text.
        case targetRead(TakeID, editable: Bool)
        case targetRetryDue(TakeID)
        case targetWaitElapsed(TakeID)
        /// A click was taken and its text is being pasted; `requestShown` when the pill still asked for it.
        case lateClickPasting(requestShown: Bool)
        /// The shell put up a message of its own, outside `flash`.
        case messageShown
        /// `text` is given when the text may still wait for a click.
        case pasteEnded(PasteOutcome, text: String?)
        /// Whatever had the pill is done with it: a message, a click wait, the hotkey prompt, download progress.
        case pillFreed
        /// A model download failed, outside any dictation.
        case downloadFailed
        /// Oro is quitting: nothing more is pasted, and later events do nothing.
        case quit
    }

    public enum Transcript: Equatable, Sendable {
        case silence
        case failed
        case text(String)
    }

    public enum Notice: Equatable, Sendable {
        case microphoneNotAllowed
        case microphoneUnavailable
        case nothingHeard
        case writeFailed
        /// `writeFailed`, for takes spoken before the latest one; `several` when it stands for more than one.
        case earlierWriteFailed(several: Bool)
        case cancelled
        case downloadFailed
        /// Takes are held, unwritten, until a model loads.
        case keptWithoutModel(missing: Bool)
        case pasted
        case sent(String)
        case kept(String)
    }

    public enum Effect: Equatable, Sendable {
        /// Start keeping a take under this ID; `drop` is the last effect that names it.
        case create(TakeID)
        case drop(TakeID)
        case openMicrophone(TakeID)
        case closeMicrophone
        case openModelSettings
        case openPermissionsSettings
        case stopWaitingForClick
        case readTarget(TakeID)
        /// Start the pause before the second read, then send `targetRetryDue`.
        case retryTarget(TakeID)
        /// The text is ready but the box is still being read: start the short wait, then send `targetWaitElapsed`.
        case awaitTarget(TakeID)
        case showListening
        /// Says for a moment which microphone is in use.
        case showSwitched(String)
        /// Start sound, muting and the word spotter.
        case startCues(TakeID)
        case markReleased(TakeID)
        case restoreSound
        case showWriting
        /// `showWriting` for a take that has no model yet.
        case showLoading
        /// `showWriting` for a take that will be held: no model is coming.
        case showKeeping
        /// Puts the pill back to what the released takes call for.
        case showPill(Pill)
        /// Load the chosen model again, after it failed.
        case retryLoad
        case startTail(TakeID)
        /// Stop the tail's timer and close the microphone, then send `microphoneClosed`.
        case finishTail(TakeID)
        case showIdle
        case transcribe(TakeID)
        case paste(TakeID, String)
        case remember(String)
        case keepForClick(String, PasteOutcome)
        /// Show a message, then send `pillFreed`, unless something else has taken the pill since.
        case flash(Notice)
    }

    /// A released take, until it is delivered or dropped.
    private struct Writing: Sendable {
        let id: TakeID
        var cancelled = false
        var closed = false
        /// Handed to transcription, which happens once.
        var sent = false
        /// Set once written; the take then only waits for its turn and its target.
        var text: String?
        var awaitingTarget = false
    }

    private enum TargetRead: Sendable { case first, retryDue, again }

    /// The take heard since key-down, not yet kept.
    private var captured: TakeID?
    /// The microphone that take moved to, said once the press counts.
    private var capturedSwitch: String?
    /// The take being listened to.
    public private(set) var listening: TakeID?
    /// The released take still recording its last moments.
    private var tail: TakeID?
    private var writing: [Writing] = []  // oldest first
    /// Takes whose target isn't known yet.
    private var reading: [TakeID: TargetRead] = [:]
    /// Takes that couldn't be written and haven't been reported.
    private var unshownFailures: Set<TakeID> = []
    /// The last take that was listened to.
    private var latest: TakeID = 0
    /// Pastes asked for that haven't ended, late clicks' too.
    private var pasting = 0
    private var pillAsking = false
    /// Whether a message is up that nothing has taken down.
    private var messageUp = false
    private var untoldKept = false
    /// Where a late click's text ended up, held because a newer message was up.
    private var untoldPaste: String?
    private var untoldDownload = false
    public private(set) var model: Model
    private var hasQuit = false
    private var lastID: TakeID = 0

    public init(model: Model = .loading) { self.model = model }

    public var isListening: Bool { listening != nil }
    /// A press has the microphone: captured before it counts, or listening.
    public var hasPress: Bool { captured != nil || listening != nil }
    /// Listening, or a released take isn't delivered or dropped yet, cancelled ones included.
    public var isBusy: Bool { isListening || !writing.isEmpty }
    /// `isBusy`, apart from takes held for a model that isn't coming: those may wait for ever.
    public var isWorking: Bool { isListening || writing.contains { !isStranded($0) } }
    /// Whether a released take still waits for a model.
    public var hasWaiting: Bool { writing.contains(where: isWaiting) }
    /// Whether Escape has a take to cancel. Not one held with no model coming, which shows no pill,
    /// so Escape in another app must not drop it.
    public var canCancel: Bool { writing.contains { !$0.cancelled && !isStranded($0) } }

    /// Says so whenever Escape would cancel a take.
    private var restingPill: Pill {
        guard canCancel else { return .hidden }
        guard model != .ready, writing.contains(where: isWaiting) else { return .writing }
        if model == .loading { return .loading }
        // With no model coming, only a take already handed over is being written.
        return writing.contains { $0.sent && !$0.cancelled } ? .writing : .keeping
    }

    private var modelComing: Bool { model == .ready || model == .loading }
    private func isWaiting(_ take: Writing) -> Bool { !take.sent && !take.cancelled }
    private func isStranded(_ take: Writing) -> Bool { !modelComing && isWaiting(take) && take.closed }

    /// Nothing is under way that a message would cover, or that would cover the message.
    private var pillIsFree: Bool { !isListening && !canCancel && pasting == 0 && !pillAsking }

    /// `pillAsking` is whether the pill is asking for a click or a new hotkey, which no held message may cover.
    public mutating func handle(_ event: Event, pillAsking: Bool = false) -> [Effect] {
        guard !hasQuit else { return [] }
        if event == .quit {
            hasQuit = true
            return writing.compactMap { $0.cancelled ? nil : $0.text.map(Effect.remember) }
        }
        self.pillAsking = pillAsking
        var effects = respond(to: event) + deliver()
        for case .drop(let id) in effects { reading[id] = nil }
        for effect in effects {
            switch effect {
            case .flash, .keepForClick: messageUp = true
            case .showListening, .showWriting, .showLoading, .showKeeping, .showPill: messageUp = false
            default: break
            }
        }
        // Held messages go up one at a time, each once the pill is free of the one before.
        if !messageUp, pillIsFree, let notice = takeHeld() {
            messageUp = true
            effects.append(.flash(notice))
        }
        return effects
    }

    /// The next message held for a free pill. It counts as told once taken.
    private mutating func takeHeld() -> Notice? {
        if let failure = takeFailure() { return failure }
        if let message = untoldPaste {
            untoldPaste = nil
            return .kept(message)
        }
        // Said once, when no take has the pill, one still recording its tail included: this is
        // also what takes "Keeping…" down, as a held take sends nothing more.
        if untoldKept, !modelComing, hasWaiting {
            untoldKept = false
            return .keptWithoutModel(missing: model == .missing)
        }
        guard untoldDownload else { return nil }
        untoldDownload = false
        return .downloadFailed
    }

    private mutating func respond(to event: Event) -> [Effect] {
        switch event {
        case let .keyDown(micAllowed):
            guard model != .missing, !isListening, micAllowed else { return [] }
            let ended = endTail()
            guard captured == nil else { return ended }
            let id = newID()
            captured = id
            return ended + [.create(id), .openMicrophone(id)]

        case .keyAbandoned:
            return abandon()

        case let .pressed(toggle, micAllowed):
            // Stopping comes first: the model may have started reloading while you spoke.
            if toggle && isListening { return stop() }
            guard model != .missing else { return abandon() + [.openModelSettings] }
            guard model == .failed, !isListening else { return start(micAllowed: micAllowed) }
            model = .loading
            return start(micAllowed: micAllowed) + [.retryLoad]

        case let .model(new):
            guard new != model else { return [] }
            model = new
            untoldKept = !modelComing && hasWaiting
            guard hasWaiting else { return [] }
            // "Loading model…" comes down when a load fails. A message stays up for its time: the freed
            // pill then shows what the takes call for. With nothing being written or pasted, the notice
            // takes "Loading model…" down.
            let stale = !messageUp && (modelComing || canCancel || pasting > 0)
            let pill: [Effect] = !isListening && stale ? [.showPill(restingPill)] : []
            return pill + (new == .ready ? transcribeWaiting() : [])

        case let .released(hold):
            return hold ? stop() : []

        case let .shortcut(hold):
            guard hold, let id = listening else { return [] }
            listening = nil
            return [.restoreSound, .closeMicrophone, .showIdle, .showPill(restingPill), .drop(id)]

        case .escape:
            guard let newest = writing.lastIndex(where: { !$0.cancelled && !isStranded($0) }) else { return [] }
            var effects: [Effect] = []
            let said = restingPill
            // A written take, or one recorded and still waiting for a model, is owed no more callbacks.
            if writing[newest].text == nil, writing[newest].sent || !writing[newest].closed {
                writing[newest].cancelled = true
            } else {
                effects = [.drop(writing.remove(at: newest).id)]
            }
            guard !canCancel, !isListening else {
                // The last take waiting for the model is gone: "Loading model…" goes with it.
                return !isListening && !messageUp && restingPill != said ? effects + [.showPill(restingPill)] : effects
            }
            return effects + [.flash(takeFailure() ?? .cancelled)]

        case let .tailElapsed(id):
            return tail == id ? endTail() : []

        case let .microphoneClosed(id):
            guard tail != id, let index = writing.firstIndex(where: { $0.id == id && !$0.closed }) else { return [] }
            guard !writing[index].cancelled else {
                writing.remove(at: index)
                return [.drop(id)]
            }
            writing[index].closed = true
            return model == .ready ? transcribeWaiting() : []

        case let .microphoneFailed(id):
            if captured == id { return abandon() }
            guard listening == id else { return [] }
            listening = nil
            return [.restoreSound, .showIdle, .flash(.microphoneUnavailable), .drop(id)]

        case let .microphoneSwitched(id, name):
            if captured == id { capturedSwitch = name }
            return listening == id ? [.showSwitched(name)] : []

        case let .transcribed(id, transcript):
            guard let index = writing.firstIndex(where: { $0.id == id && $0.sent && $0.text == nil }) else { return [] }
            guard !writing[index].cancelled else {
                writing.remove(at: index)
                return [.drop(id)]  // no paste, no history
            }
            if case let .text(text) = transcript, !text.isEmpty {
                writing[index].text = text
                return []
            }
            writing.remove(at: index)
            // Silence gives way to a newer take. A failure also waits for older ones, whose "Pasted" would cover it.
            if transcript == .failed { unshownFailures.insert(id) }
            let othersHaveThePill = isListening
                || writing.contains { !$0.cancelled && !isStranded($0) && (transcript == .failed || $0.id > id) }
            guard !othersHaveThePill else { return [.drop(id)] }
            let notice = takeFailure() ?? (transcript == .failed ? nil : .nothingHeard)
            return (notice.map { [.flash($0)] } ?? []) + [.drop(id)]

        case let .targetRead(id, editable):
            guard let read = reading[id], read != .retryDue else { return [] }
            let stillActive = listening == id || writing.contains { $0.id == id && !$0.cancelled && $0.text == nil }
            // The second read stays alive while listening or transcribing.
            guard read == .first, !editable, stillActive else {
                reading[id] = nil
                return []
            }
            reading[id] = .retryDue
            return [.retryTarget(id)]

        case let .targetRetryDue(id):
            guard reading[id] == .retryDue else { return [] }
            let stillActive = listening == id || writing.contains { $0.id == id && !$0.cancelled }
            guard stillActive else {
                reading[id] = nil
                return []
            }
            // If transcription already finished while waiting to retry, clear reading so deliver() fires now.
            if writing.contains(where: { $0.id == id && !$0.cancelled && $0.text != nil }) {
                reading[id] = nil
                return []
            }
            reading[id] = .again
            return [.readTarget(id)]

        case let .targetWaitElapsed(id):
            if writing.contains(where: { $0.id == id && $0.awaitingTarget }) { reading[id] = nil }
            return []

        case let .pasteEnded(outcome, text):
            pasting = max(0, pasting - 1)
            // Newer text is on the clipboard now, so an older paste's message about it is no longer true.
            if outcome != .pasted { untoldPaste = nil }
            // A new take may have started meanwhile; its pill stays up.
            guard !isListening else { return [] }
            switch outcome {
            // A late click's paste (no text) took the click message down, so the takes get the pill back.
            case .pasted:
                return delivered(.pasted, lateClick: text == nil)
            case .sent(let message):
                return delivered(.sent(message), lateClick: text == nil)
            case .kept(let message):
                if let text { return [.keepForClick(text, outcome)] }
                guard !messageUp, !pillAsking else {
                    untoldPaste = message
                    return []
                }
                return [.flash(.kept(message))]
            }

        case let .lateClickPasting(requestShown):
            // Counted like any paste, so no held message goes up only for "Pasted" to cover it.
            pasting += 1
            return requestShown ? [.showPill(restingPill)] : []

        case .messageShown:
            messageUp = true
            return []

        case .pillFreed:
            return isListening ? [] : [.showPill(restingPill)]

        case .downloadFailed:
            untoldDownload = true
            return []

        case .quit:
            return []  // answered in `handle`
        }
    }

    /// What the pill does when a paste went through. A takes' pill stays; a late click's paste gives it back.
    private mutating func delivered(_ notice: Notice, lateClick: Bool) -> [Effect] {
        // A message or question that went up since the click stays: the click was older.
        guard !(lateClick && (messageUp || pillAsking)) else { return [] }
        guard canCancel else { return [.flash(takeFailure() ?? notice)] }
        return lateClick ? [.showPill(restingPill)] : []
    }

    /// Every recorded take not yet handed over, in the order spoken.
    private mutating func transcribeWaiting() -> [Effect] {
        var effects: [Effect] = []
        for index in writing.indices where writing[index].closed && isWaiting(writing[index]) {
            writing[index].sent = true
            effects.append(.transcribe(writing[index].id))
        }
        return effects
    }

    /// Delivers every written take whose turn has come. Cancelled takes hold nobody up.
    private mutating func deliver() -> [Effect] {
        var effects: [Effect] = []
        while let index = writing.firstIndex(where: { !$0.cancelled }), let text = writing[index].text {
            let id = writing[index].id
            guard reading[id] == nil else {
                if !writing[index].awaitingTarget {
                    writing[index].awaitingTarget = true
                    effects.append(.awaitTarget(id))
                }
                break
            }
            writing.remove(at: index)
            pasting += 1
            // History is saved after the paste starts, so writing it never delays the text.
            effects += [.paste(id, text), .remember(text), .drop(id)]
        }
        return effects
    }

    /// The next failure message, once the pill is free for it: no take listening or being written, no paste
    /// whose "Pasted" would cover it, and no wait for a click. The latest take's own failure comes first, then
    /// one message for all the older ones. A failure counts as shown once taken.
    private mutating func takeFailure() -> Notice? {
        guard !unshownFailures.isEmpty, pillIsFree else { return nil }
        if unshownFailures.remove(latest) != nil { return .writeFailed }
        defer { unshownFailures = [] }
        return .earlierWriteFailed(several: unshownFailures.count > 1)
    }

    private mutating func newID() -> TakeID {
        lastID += 1
        return lastID
    }

    private mutating func abandon() -> [Effect] {
        guard let id = captured else { return [] }
        captured = nil
        capturedSwitch = nil
        return [.closeMicrophone, .drop(id)]
    }

    private mutating func start(micAllowed: Bool) -> [Effect] {
        guard !isListening else { return [] }
        let before: [Effect] = [.stopWaitingForClick] + endTail()
        guard micAllowed else {
            return before + abandon() + [.flash(.microphoneNotAllowed), .openPermissionsSettings]
        }
        // The microphone is already open, with the audio since key-down, after a hold delay or a toggle tap.
        let kept = captured
        captured = nil
        defer { capturedSwitch = nil }
        let id = kept ?? newID()
        listening = id
        latest = id
        reading[id] = .first
        // The pill goes up before the microphone starts: starting it can take a moment
        // (a Bluetooth headset waking, say), and the pill is how you know Oro heard the press.
        return before
            + (kept == nil ? [.create(id)] : [])
            + [.readTarget(id), .showListening]
            + (kept == nil ? [.openMicrophone(id)] : [])
            + [.startCues(id)]
            + (capturedSwitch.map { [.showSwitched($0)] } ?? [])
    }

    private mutating func stop() -> [Effect] {
        guard let id = listening else { return [] }
        listening = nil
        writing.append(Writing(id: id))
        tail = id
        untoldKept = !modelComing
        let show: Effect = switch restingPill {
        case .loading: .showLoading
        case .keeping: .showKeeping
        case .writing, .hidden: .showWriting
        }
        return [.markReleased(id), .restoreSound, show, .startTail(id)]
    }

    /// Ends the tail of the last take now, if it is still recording. A new take does this before it starts.
    private mutating func endTail() -> [Effect] {
        guard let id = tail else { return [] }
        tail = nil
        return [.finishTail(id)]
    }
}
