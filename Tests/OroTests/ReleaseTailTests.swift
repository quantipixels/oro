import OroCore
import XCTest

final class ReleaseTailTests: XCTestCase {
    private let rule = ReleaseTail.Rule(quiet: 0.15, belowPeak: 35, ceiling: -45)

    /// Feeds stretches of one level each, in buffers of `size` samples at 16 kHz from time 10.
    private func tail(_ stretches: [(level: Float, ms: Int)], size: Int = 512, timed: Bool = true) -> ReleaseTail {
        var tail = ReleaseTail(rule: rule)
        let samples = stretches.flatMap { [Float](repeating: $0.level, count: $0.ms * 16) }
        for offset in stride(from: 0, to: samples.count, by: size) {
            samples[offset..<min(offset + size, samples.count)].withContiguousStorageIfAvailable {
                tail.hear($0, rate: 16_000, from: timed ? 10 + Double(offset) / 16_000 : nil)
            }
        }
        return tail
    }

    func testSpeechThenEnoughSilenceIsHeardOut() {
        for size in [100, 512, 2048, 4800] {
            XCTAssertTrue(tail([(0.3, 300), (0.0005, 150)], size: size).heard(through: 10.4), "\(size)")
            XCTAssertFalse(tail([(0.3, 300), (0.0005, 140)], size: size).heard(through: 10.4), "\(size)")
        }
    }

    func testAudioUpToTheReleaseMustHaveArrived() {
        let heard = tail([(0.3, 300), (0, 200)])
        XCTAssertTrue(heard.heard(through: 10.5))
        XCTAssertFalse(heard.heard(through: 10.51))
    }

    func testTheGapInsideAWordAndAQuietLastConsonantAreNotTheEnd() {
        XCTAssertFalse(tail([(0.3, 300), (0, 100)]).heard(through: 10), "a stop's closure")
        XCTAssertFalse(tail([(0.3, 300), (0, 100), (0.01, 20), (0, 100)]).heard(through: 10), "its burst")
        XCTAssertFalse(tail([(0.3, 300), (0.006, 200)]).heard(through: 10), "an f, 34 dB under the peak")
        XCTAssertFalse(tail([(0.3, 300), (0, 200), (0.3, 5)]).heard(through: 10), "a sound in the last frame")
    }

    func testARoomThatIsNotQuietOrATakeThatHeardNothingWaits() {
        XCTAssertFalse(tail([(0.5, 300), (0.006, 400)]).heard(through: 10), "38 dB under, but over the ceiling")
        XCTAssertFalse(tail([(0.01, 800)]).heard(through: 10), "noise alone")
        XCTAssertFalse(tail([(0, 800)]).heard(through: 10), "nothing at all")
        XCTAssertTrue(tail([(0.02, 300), (0.0002, 200)]).heard(through: 10), "quiet speech, quieter room")
        XCTAssertFalse(tail([(0.02, 300), (0.0005, 200)]).heard(through: 10), "quiet speech, 32 dB over the room")
    }

    /// "Send it", 150 ms, "go", let go as "go" ends, on a microphone 200 ms late: all that has arrived
    /// with stamps up to the release is the first words and the pause.
    func testAShortLastWordStillOnItsWayIsNotSilence() {
        let arrived = tail([(0.3, 300), (0, 150)])  // stamped 10.0 to 10.45; "go" was said from 10.25
        let release = 10.3, latency = 0.2
        XCTAssertTrue(arrived.heard(through: release), "taking the stamps as the time of speech, it ends and drops it")
        XCTAssertFalse(arrived.heard(through: release + latency))
    }

    func testAudioWithoutATimeNeverEndsATail() {
        XCTAssertFalse(tail([(0.3, 300), (0, 500)], timed: false).heard(through: 0))
        var lost = tail([(0.3, 300), (0, 200)])
        XCTAssertTrue(lost.heard(through: 10.4))
        [Float](repeating: 0, count: 512).withUnsafeBufferPointer { lost.hear($0, rate: 16_000, from: nil) }
        XCTAssertFalse(lost.heard(through: 10.4), "one buffer without a time")
    }

    func testTheReleaseTimeIsTheKeysUnlessItCannotBeRight() {
        XCTAssertEqual(ReleaseTail.releaseTime(event: 99.7, now: 100), 99.7)
        for wrong in [nil, 0, 100.1, 98.9] { XCTAssertEqual(ReleaseTail.releaseTime(event: wrong, now: 100), 100) }
    }

    func testTheTimerCountsFromTheReleaseWithinItsLimits() {
        for (late, expected) in [(0.0, 0.2), (0.05, 0.15), (0.15, 0.1), (3, 0.1), (-1, 0.2)] {
            let delay = ReleaseTail.timerDelay(release: 100, now: 100 + late, longest: 0.2, floor: 0.1)
            XCTAssertEqual(delay, expected, accuracy: 0.000_001, "\(late)")
        }
    }

    func testUnalignedSampleRateDropDoesNotTrap() {
        var tail = ReleaseTail(rule: rule)
        // Two 2048-sample 48 kHz buffers leave count = 256 (frame = 480).
        let hiRate = [Float](repeating: 0.3, count: 2048)
        hiRate.withUnsafeBufferPointer { tail.hear($0, rate: 48_000, from: 10.0) }
        hiRate.withUnsafeBufferPointer { tail.hear($0, rate: 48_000, from: 10.0 + 2048.0 / 48_000) }
        // Dropping to 16 kHz makes frame = 160 < count (256); must flush without trapping.
        let loRate = [Float](repeating: 0.0, count: 4000)
        let start = 10.0 + 4096.0 / 48_000
        loRate.withUnsafeBufferPointer { tail.hear($0, rate: 16_000, from: start) }
        XCTAssertTrue(tail.heard(through: start + 0.2))
    }
}
