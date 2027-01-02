import Accelerate
import Foundation

/// Whether a released take has been heard out, so its tail can end early: the audio captured up to
/// the release has arrived and ends in silence. Cutting a last word is worse than waiting, so anything
/// in doubt answers no. Times are seconds on the host clock.
public struct ReleaseTail: Sendable {
    public struct Rule: Sendable {
        /// How long the captured audio must have been quiet. Longer than the gap inside a word.
        public var quiet: TimeInterval
        /// Quiet is this far below the loudest sound of the take, in dB, and also under `ceiling` dBFS.
        public var belowPeak, ceiling: Float

        public init(quiet: TimeInterval, belowPeak: Float, ceiling: Float) {
            self.quiet = quiet
            self.belowPeak = belowPeak
            self.ceiling = ceiling
        }
    }

    private let rule: Rule
    private let quietThreshold: Float
    private let belowPeakFactor: Float
    private var peak: Float = 0
    private var quiet: TimeInterval = 0
    private var captured: TimeInterval = -.infinity
    /// A buffer came without a time, so how far the capture has got can't be trusted.
    private var untimed = false
    /// The 10 ms frame being filled, which can span two buffers.
    private var sum: Float = 0
    private var count = 0
    private var rate = 0.0

    public init(rule: Rule) {
        self.rule = rule
        self.quietThreshold = pow(10, rule.ceiling / 20)
        self.belowPeakFactor = pow(10, -rule.belowPeak / 20)
    }

    /// Takes the next buffer, mono, whose first sample was captured at `start`.
    public mutating func hear(_ samples: UnsafeBufferPointer<Float>, rate: Double, from start: TimeInterval?) {
        if let start { captured = start + Double(samples.count) / rate } else { untimed = true }
        self.rate = rate
        let frame = max(1, Int(rate / 100))
        let total = samples.count
        guard total > 0, let base = samples.baseAddress else { return }
        var offset = 0
        while offset < total {
            let take = min(max(1, frame - count), total - offset)
            var chunkSum: Float = 0
            vDSP_svesq(base + offset, 1, &chunkSum, vDSP_Length(take))
            sum += chunkSum
            count += take
            offset += take
            if count >= frame {
                let level = (sum / Float(count)).squareRoot()
                if level > peak { peak = level }
                quiet = isQuiet(level) ? quiet + Double(count) / rate : 0
                sum = 0
                count = 0
            }
        }
    }

    public func heard(through release: TimeInterval) -> Bool {
        guard !untimed, captured >= release else { return false }
        var stretch = quiet
        if count > 0 { stretch = isQuiet((sum / Float(count)).squareRoot()) ? quiet + Double(count) / rate : 0 }
        return stretch >= rule.quiet - 0.000_1  // rounding in the sum of frames
    }

    /// Strictly under, so a take that has heard nothing is never quiet.
    private func isQuiet(_ level: Float) -> Bool {
        level < min(quietThreshold, peak * belowPeakFactor)
    }

    /// When the key was let go: its event's time, unless that is missing or can't be right.
    public static func releaseTime(event: TimeInterval?, now: TimeInterval) -> TimeInterval {
        guard let event, event <= now, event > now - 1 else { return now }
        return event
    }

    /// How long from `now` the tail's timer runs: to `longest` after the release, but at least `floor`,
    /// so audio captured up to the release can still arrive, and never more than `longest`.
    public static func timerDelay(release: TimeInterval, now: TimeInterval,
                                  longest: TimeInterval, floor: TimeInterval) -> TimeInterval {
        min(longest, max(floor, release + longest - now))
    }
}
