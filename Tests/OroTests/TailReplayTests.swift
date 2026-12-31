import AVFoundation
import OroCore
import XCTest
@testable import Oro

/// Replays recordings through the tail's rule, with no microphone:
/// `ORO_TAIL_FOLDER=/path/to/recordings swift test --filter TailReplayTests`.
///
/// Each recording is one take that starts with speech and may end in silence. It is also replayed 12 and
/// 24 dB quieter, and with room noise at -55 and -42 dBFS. Speech ends at the last 10 ms within 45 dB of
/// the loudest. A case is cut when the rule stops before speech that a fixed 200 ms tail would have kept.
/// Each is replayed from microphones up to 300 ms late, with the rule told how late. Buffer sizes,
/// delivery delays and latencies are assumed; only a live microphone shows what it really gives.
final class TailReplayTests: XCTestCase {
    private static let releases = [-0.05, 0, 0.05, 0.1, 0.2, 0.4]

    func testNoWordIsCut() throws {
        guard let folder = ProcessInfo.processInfo.environment["ORO_TAIL_FOLDER"] else {
            throw XCTSkip("set ORO_TAIL_FOLDER to a folder of recordings")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)
            .filter { ["wav", "m4a", "caf"].contains($0.pathExtension) }.sorted { $0.path < $1.path }
        XCTAssertFalse(files.isEmpty)
        var waits: [Double: [(size: Int, wait: Double)]] = [:], cases = 0
        var cuts: [String] = []
        var random = SystemRandomNumberGenerator()
        for file in files {
            let (clean, rate) = try read(file)
            let speechEnd = end(clean, rate: rate)
            // A second and a quarter more of the recording's own quietest 20 ms, so a release can come after it ends.
            let window = Int(rate / 50)
            let quietest = stride(from: 0, through: clean.count - window, by: window / 2)
                .map { clean[$0..<($0 + window)] }.min { rms($0) < rms($1) }!
            let take = clean + Array([ArraySlice<Float>](repeating: quietest, count: 60).joined())
            var variants = [("as recorded", take)]
            for decibels in [12, 24] {
                let gain = pow(10, -Float(decibels) / 20)
                variants.append(("-\(decibels) dB", take.map { $0 * gain }))
            }
            for level in [-55, -42] {
                // Low rumble with some hiss, scaled to the level.
                var rumble: Float = 0
                let noise = take.map { _ -> Float in
                    let white = Float.random(in: -1...1, using: &random)
                    rumble = 0.98 * rumble + 0.2 * white
                    return rumble + 0.3 * white
                }
                let gain = pow(10, Float(level) / 20) / rms(noise[...])
                variants.append(("noise \(level) dBFS", zip(take, noise).map { $0 + $1 * gain }))
            }
            for (variant, samples) in variants {
                for size in [512, 2048, 4800] {
                    for delay in [0.01, 0.05, 0.15] {
                        for after in Self.releases where speechEnd + after > 0 {
                            for phase in [size / 4, size / 2, size * 3 / 4, size] {
                                for latency in [0, 0.03, 0.1, 0.16, 0.2, 0.3] {
                                    let (wait, lost) = replay(samples, rate: rate, speechEnd: speechEnd, release: speechEnd + after,
                                                              size: size, first: phase, delay: delay, latency: latency)
                                    if latency == 0.03 { waits[after, default: []].append((size, wait)) }
                                    cases += 1
                                    if lost > 0 {
                                        cuts.append("\(file.lastPathComponent), \(variant), \(size) frames, \(Int(delay * 1000)) ms late, "
                                            + "latency \(Int(latency * 1000)) ms, released \(Int(after * 1000)) ms: \(Int(lost * 1000)) ms lost")
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        print("tail replay: \(files.count) recordings, \(cases) cases, \(cuts.count) cut")
        print("released (ms) | at 30 ms latency, wait median/95th (ms): all sizes, 512, 2048, 4800 frames | fixed tail")
        for after in Self.releases {
            let columns = [nil, 512, 2048, 4800].map { size -> String in
                let sorted = waits[after, default: []].filter { size == nil || $0.size == size }.map(\.wait).sorted()
                guard !sorted.isEmpty else { return "-" }
                return String(format: "%3.0f/%3.0f", sorted[sorted.count / 2] * 1000, sorted[sorted.count * 95 / 100] * 1000)
            }
            print(String(format: "%5.0f | ", after * 1000) + columns.joined(separator: " | ") + " | 200/200")
        }
        cuts.prefix(30).forEach { print($0) }
        XCTAssertEqual(cuts.count, 0, "cases cut")
    }

    /// The wait after release, and how many seconds of speech the fixed tail would have kept and this lost.
    private func replay(_ samples: [Float], rate: Double, speechEnd: Double, release: Double,
                        size: Int, first: Int, delay: Double, latency: Double) -> (wait: Double, lost: Double) {
        var tail = ReleaseTail(rule: Config.Recording.tailRule)
        let longest = Config.Recording.releaseTail
        var stop = release + longest, fed = 0, new = 0.0, old = 0.0
        var next = first
        while fed < samples.count {
            let upTo = min(next, samples.count), captured = Double(upTo) / rate, arrives = captured + latency + delay
            if arrives > release + longest { break }
            old = captured
            if arrives <= stop {
                samples.withUnsafeBufferPointer {
                    tail.hear(UnsafeBufferPointer(rebasing: $0[fed..<upTo]), rate: rate, from: Double(fed) / rate + latency)
                }
                new = captured
                if stop == release + longest, tail.heard(through: release + latency) { stop = max(arrives, release) }
            }
            fed = upTo
            next += size
        }
        return (stop - release, max(0, min(old, speechEnd) - new))
    }

    private func end(_ samples: [Float], rate: Double) -> Double {
        let frame = Int(rate / 100)
        let levels = stride(from: 0, to: samples.count, by: frame).map { rms(samples[$0..<min($0 + frame, samples.count)]) }
        let threshold = max(levels.max()! * pow(10, -45 / 20), 0.001)
        return Double(min(samples.count, (levels.lastIndex { $0 > threshold }! + 1) * frame)) / rate
    }

    private func read(_ file: URL) throws -> (samples: [Float], rate: Double) {
        let audio = try AVAudioFile(forReading: file)
        let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(audio.length))!
        try audio.read(into: buffer)
        let samples = Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength)))
        return (samples, audio.processingFormat.sampleRate)
    }
}
