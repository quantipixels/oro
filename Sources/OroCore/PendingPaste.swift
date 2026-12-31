import Foundation

/// How a paste ended.
public enum PasteOutcome: Equatable, Sendable {
    case pasted
    /// Sent to a box that can't show whether it arrived; the message says where the text is too.
    case sent(String)
    /// Not pasted, or not confirmed; the message says why and where the text is.
    case kept(String)
}

/// A finished take whose text had nowhere to go, waiting for the next text box you click.
/// Only one is ever waiting. This holds no UI and no timers: the caller asks it, and the clock is injected.
public struct PendingPaste {
    public private(set) var text: String?
    private var expires = Date.distantPast
    private let window: TimeInterval
    private let trigger: String
    private let now: () -> Date

    /// `trigger` is how the message of an outcome that had no text box starts.
    public init(window: TimeInterval, trigger: String, now: @escaping () -> Date = Date.init) {
        self.window = window
        self.trigger = trigger
        self.now = now
    }

    /// Whether a take is still waiting and its window hasn't ended.
    public var isWaiting: Bool { text != nil && now() < expires }

    /// Starts waiting, replacing any earlier take, when the take ended with no text box and the feature is on.
    public mutating func begin(_ text: String, after outcome: PasteOutcome, enabled: Bool) -> Bool {
        guard enabled, case .kept(let message) = outcome, message.hasPrefix(trigger) else { return false }
        self.text = text
        expires = now().addingTimeInterval(window)
        return true
    }

    /// A click landed. Returns the text to paste when it landed in a box that takes it; otherwise keeps waiting.
    /// Oro's own windows and password fields never take it, and nothing is taken after the window ends.
    public mutating func clicked(editable: Bool, secure: Bool, ours: Bool) -> String? {
        guard isWaiting, editable, !secure, !ours else { return nil }
        defer { text = nil }
        return text
    }

    /// Ends the wait once its window has passed. True when it just ended.
    public mutating func expire() -> Bool {
        guard text != nil, !isWaiting else { return false }
        text = nil
        return true
    }

    /// Ends the wait for any other reason: Escape, a new take, the setting turned off, quitting. True if one was waiting.
    @discardableResult
    public mutating func stop() -> Bool {
        defer { text = nil }
        return text != nil
    }
}
