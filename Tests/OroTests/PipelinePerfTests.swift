import XCTest
@testable import Oro
import OroCore

final class PipelinePerfTests: XCTestCase {
    func testTakeAccumulatesOffMainAndDrainsOnce() {
        let take = Take()
        let group = DispatchGroup()
        let queue = DispatchQueue(label: "OroTests.take", qos: .userInteractive)

        for i in 0..<8 {
            group.enter()
            queue.async {
                let chunk = [Float](repeating: Float(i), count: 512)
                if i.isMultiple(of: 2) {
                    take.appendSamples(chunk)
                } else {
                    chunk.withUnsafeBufferPointer { take.appendSamples($0) }
                }
                group.leave()
            }
        }
        group.wait()

        let drained = take.drainSamples()
        XCTAssertEqual(drained.count, 8 * 512)
        XCTAssertTrue(take.drainSamples().isEmpty)
    }

    func testRmsBufferMatchesArraySlice() {
        let values: [Float] = [0.1, -0.2, 0.5, -0.8, 0.3]
        let sliceRms = rms(values[...])
        let bufferRms = values.withUnsafeBufferPointer { rms($0) }
        XCTAssertEqual(bufferRms, sliceRms, accuracy: 1e-6)
        XCTAssertEqual(rms(UnsafeBufferPointer<Float>(start: nil, count: 0)), 0)
    }

    func testLevelMeterThrottleCoalescesToAnimationCadenceAndKeepsPeak() {
        var uptime: TimeInterval = 10
        let throttle = LevelMeterThrottle(interval: 0.08, now: { uptime })

        // First sample emits immediately.
        XCTAssertEqual(throttle.push(0.2), 0.2)

        // Samples within 0.08s are coalesced while holding the loudest peak.
        uptime += 0.02
        XCTAssertNil(throttle.push(0.4))
        uptime += 0.02
        XCTAssertNil(throttle.push(0.9))
        uptime += 0.02
        XCTAssertNil(throttle.push(0.3))

        // Once 0.08s has elapsed, the peak (0.9) is emitted and the peak resets.
        uptime += 0.025
        XCTAssertEqual(throttle.push(0.1), 0.9)

        uptime += 0.08
        XCTAssertEqual(throttle.push(0.25), 0.25)

        // Reset lets the next take emit immediately.
        throttle.reset()
        XCTAssertEqual(throttle.push(0.15), 0.15)
    }

    func testTrimSilenceHandlesEmptySilentShortAndPaddedSpeech() {
        XCTAssertEqual(sampleRate, 16_000)
        XCTAssertEqual(rms([]), 0)
        XCTAssertEqual(trimSilence([]), [])
        XCTAssertEqual(trimSilence([Float](repeating: 0.5, count: 100)), [])
        XCTAssertEqual(trimSilence([Float](repeating: 0, count: sampleRate * 2)), [])

        // Speech surrounded by 1s leading and 1s trailing silence.
        var audio = [Float](repeating: 0, count: sampleRate)
        audio += [Float](repeating: 0.2, count: sampleRate / 2)
        audio += [Float](repeating: 0, count: sampleRate)

        let trimmed = trimSilence(audio)
        // 0.25s leading pad + 0.5s speech + 0.25s trailing pad = 1.0s = sampleRate
        XCTAssertEqual(trimmed.count, sampleRate)
        XCTAssertEqual(trimmed.first, 0)
        XCTAssertEqual(trimmed[sampleRate / 4], 0.2)

        // Very short speech burst is zero-padded to the 1-second model minimum.
        let burst = [Float](repeating: 0.3, count: sampleRate / 10)
        let padded = trimSilence(burst)
        XCTAssertEqual(padded.count, sampleRate)
        XCTAssertEqual(padded.first, 0.3)
        XCTAssertEqual(padded.last, 0)
    }

    func testHotkeyWatchdogBacksOffWhenRunning() {
        XCTAssertEqual(HotkeyWatchdog.interval(isRunning: false), Config.Watchdog.hotkeyRetry)
        XCTAssertEqual(HotkeyWatchdog.interval(isRunning: true), Config.Watchdog.hotkeyHealthy)
        XCTAssertGreaterThan(HotkeyWatchdog.interval(isRunning: true), HotkeyWatchdog.interval(isRunning: false))
        XCTAssertGreaterThan(HotkeyWatchdog.tolerance(isRunning: true), 0)
    }

    func testWordsPrecompilesFixesAndTracksDirectMutations() {
        var words = Words("e clair -> Éclair\num ->")
        XCTAssertEqual(words.apply("Um, use e clair"), "Use Éclair")
        XCTAssertEqual(words.apply("e clair again"), "Éclair again")

        // Mutating fixes directly keeps the compiled pattern in sync.
        words.fixes.append(("oro app", "Oro"))
        XCTAssertEqual(words.apply("open oro app"), "open Oro")
    }
}
