/// What is on the pill, as far as the rules for changing it care. A message and the click request
/// end on their own timers; nothing else does.
public enum PillContent: Equatable, Sendable {
    case hidden, listening, message, clickRequest, hotkeyPrompt, downloading
    /// What the takes call for.
    case resting(DictationMachine.Pill)

    /// What a freed pill shows: a request still open, or else what the takes call for.
    public static func freed(_ pill: DictationMachine.Pill, clickWaiting: Bool, recordingHotkey: Bool) -> PillContent {
        if clickWaiting { return .clickRequest }
        if recordingHotkey { return .hotkeyPrompt }
        return pill == .hidden ? .hidden : .resting(pill)
    }

    /// Whether download progress may replace this: nothing, or only takes waiting for a model.
    public func yieldsToProgress(listening: Bool, recordingHotkey: Bool, ready: Bool, busy: Bool) -> Bool {
        guard !listening, !recordingHotkey, !ready || !busy else { return false }
        return self == .hidden || self == .downloading || self == .resting(.loading)
    }

    /// What to do once a message has had its time: it may have covered a take still being heard.
    public static func afterMessage(listening: Bool) -> AfterRecording {
        listening ? .showListening : .free
    }

    public enum AfterRecording: Equatable, Sendable { case leave, showListening, free }

    /// What to do with the pill once the new hotkey is recorded or given up. The end of a recording
    /// may be the last thing to happen, so only what ends by itself is left.
    public func afterRecording(listening: Bool) -> AfterRecording {
        if self == .message || self == .clickRequest { return .leave }
        return listening ? .showListening : .free
    }
}
