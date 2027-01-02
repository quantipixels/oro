import Foundation

/// When to look again while waiting on another app. The clock, the timer and the look are
/// handed in, so the timing is tested without waiting.
public struct Poll {
    private let now: () -> TimeInterval
    private let after: (TimeInterval, @escaping () -> Void) -> Void

    public init(now: @escaping () -> TimeInterval, after: @escaping (TimeInterval, @escaping () -> Void) -> Void) {
        self.now = now
        self.after = after
    }

    /// Strict slack for cursor landing confirmation: counts 1–2 require exact match, larger pastes allow up to 2.
    public static func cursorSlack(count: Int) -> Int {
        min(2, max(0, count - 2))
    }

    /// True when `after` is within `cursorSlack(count:)` of `before + count`.
    public static func cursorMatches(before: Int, after: Int, count: Int) -> Bool {
        abs(after - (before + count)) <= cursorSlack(count: count)
    }

    /// Character-count delta confirmation, used only when caret is unreadable and `AXSelectedText` length is known.
    /// Returns nil (unchecked) when `count - selectedLength == 0`.
    public static func charCountMatches(before: Int, after: Int, count: Int, selectedLength: Int) -> Bool? {
        let delta = count - selectedLength
        guard delta != 0 else { return nil }
        return (after - before) == delta
    }

    /// Whether the cursor reaches `end` (within `tolerance`) after a paste made just now. It is looked at `times` times, waiting
    /// `step` before each, counted from the last answer so slow reads get the app more time, not less.
    /// `early` adds looks before the first of those, in time since the paste, earliest first; one missed
    /// because a read was slow is skipped. Only one read is out at a time.
    /// Calls back true as soon as the cursor is within `tolerance` of `end`. Only the last look decides the rest:
    /// false when the cursor is elsewhere, nil when it can't be read.
    public func cursor(reaches end: Int, tolerance: Int = 0, early: [TimeInterval], every step: TimeInterval, times: Int,
                       read: @escaping (@escaping (Int?) -> Void) -> Void, done: @escaping (Bool?) -> Void) {
        let pasted = now()
        /// `number` counts the looks after the early ones, which are 0.
        func look(in wait: TimeInterval, number: Int, due: TimeInterval) {
            after(wait) {
                read { cursor in
                    if let cursor, abs(cursor - end) <= tolerance { return done(true) }
                    if number >= times { return done(cursor == nil ? nil : false) }
                    if number > 0 { return look(in: step, number: number + 1, due: due) }
                    let elapsed = now() - pasted
                    // Past `due` too: a timer can fire a hair early.
                    if let next = early.first(where: { $0 > max(due, elapsed) }) {
                        look(in: next - elapsed, number: 0, due: next)
                    } else {
                        look(in: max(0, step - elapsed), number: 1, due: step)
                    }
                }
            }
        }
        let first = early.first ?? step
        look(in: first, number: early.isEmpty ? 1 : 0, due: first)
    }

    /// Looks every `step` until `ready` answers true, giving up after `limit`.
    public func until(_ ready: @escaping () -> Bool, every step: TimeInterval, for limit: TimeInterval,
                      done: @escaping (Bool) -> Void) {
        let end = now() + limit
        func look() {
            if ready() { return done(true) }
            guard now() < end else { return done(false) }
            after(step) { look() }
        }
        look()
    }
}
