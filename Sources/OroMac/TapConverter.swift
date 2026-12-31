@preconcurrency import AVFoundation
import OroCore

/// Turns one engine's buffers into mono Float32 at the model's rate. One rate converter
/// lives as long as the engine, so there is no seam between buffers, and `finish()` gets
/// out the last few milliseconds it still holds.
final class TapConverter: @unchecked Sendable {
    private let lock = NSLock()
    private let output: AVAudioFormat
    private let log: @Sendable (String) -> Void
    private let listener: MicListener
    private var converter: AVAudioConverter?
    private let newConverter: (AVAudioFormat, AVAudioFormat) -> AVAudioConverter?
    private var tail: ReleaseTail
    /// The release being waited for, and what to call once it has been heard out.
    private var awaited: (release: TimeInterval, heard: @Sendable () -> Void)?
    /// The input's delay; until it is known, and when it can't be trusted, no tail ends early.
    private var latency: TimeInterval?
    private var finished = false
    private var failureLogged = false
    /// Why the last conversion failed.
    private var problem = ""
    private var delivered = 0

    init(sampleRate: Int, tailRule: ReleaseTail.Rule, log: @escaping @Sendable (String) -> Void,
         listener: MicListener,
         newConverter: @escaping (AVAudioFormat, AVAudioFormat) -> AVAudioConverter? = { AVAudioConverter(from: $0, to: $1) }) {
        tail = ReleaseTail(rule: tailRule)
        self.newConverter = newConverter
        output = AVAudioFormat(standardFormatWithSampleRate: Double(sampleRate), channels: 1)!
        self.log = log
        self.listener = listener
    }

    /// Called on the audio thread. Does nothing after `finish()`, so a late buffer
    /// from an engine already let go adds nothing.
    func feed(_ buffer: AVAudioPCMBuffer, at time: AVAudioTime) {
        lock.withLock {
            guard !finished, buffer.frameLength > 0 else { return }
            guard let mono = mono(buffer) else { return fail("its samples are not Float32") }
            pass(mono)
            // Judged as captured, before the rate converter holds any of it back.
            if let data = mono.floatChannelData?[0] {
                let start = time.isHostTimeValid ? AVAudioTime.seconds(forHostTime: time.hostTime) : nil
                tail.hear(UnsafeBufferPointer(start: data, count: Int(mono.frameLength)),
                          rate: mono.format.sampleRate, from: start)
                answer()
            }
        }
    }

    func setLatency(_ latency: TimeInterval?) {
        lock.withLock {
            self.latency = latency
            answer()
        }
    }

    /// As `setLatency`, but never shortens it: audio from the slower input may still be on its way.
    func extendLatency(to latest: TimeInterval?) {
        lock.withLock { latency = latency.flatMap { known in latest.map { max(known, $0) } } }
    }

    /// Calls `heard` once, on the audio thread or now, when the audio up to `release` ends in silence.
    func await(_ release: TimeInterval, heard: @escaping @Sendable () -> Void) {
        lock.withLock {
            guard !finished else { return }
            awaited = (release, heard)
            answer()
        }
    }

    private func answer() {
        // Sound made at the release is stamped `latency` later.
        guard let awaited, let latency, tail.heard(through: awaited.release + latency) else { return }
        self.awaited = nil
        awaited.heard()
    }

    private func pass(_ mono: AVAudioPCMBuffer) {
        let rate = mono.format.sampleRate
        if rate == output.sampleRate {
            drain()  // what a converter for another rate still holds comes first
            return deliver(mono)
        }
        if converter?.inputFormat.sampleRate != rate {
            drain()
            converter = makeConverter(mono.format)
        }
        if convert(mono) { return }
        // Once more with a fresh converter. One that fails again is dropped, and the buffer with it.
        converter = makeConverter(mono.format)
        if !convert(mono) {
            converter = nil
            fail(problem)
        }
    }

    /// Returns how many samples this converter delivered in all.
    func finish() -> Int {
        lock.withLock {
            if !finished {
                drain()
                finished = true
            }
            return delivered
        }
    }

    /// One or two channels give the first, and more give their average: the levels
    /// Oro has always heard. Averaging two would halve a microphone on one input of two.
    private func mono(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard let source = buffer.floatChannelData,
              let format = AVAudioFormat(standardFormatWithSampleRate: buffer.format.sampleRate, channels: 1),
              let mixed = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
              let target = mixed.floatChannelData?[0] else { return nil }
        mixed.frameLength = buffer.frameLength
        let used = channels > 2 ? channels : 1
        for frame in 0..<frames {
            var sum: Float = 0
            for channel in 0..<used { sum += source[channel][frame * buffer.stride] }
            target[frame] = sum / Float(used)
        }
        return mixed
    }

    private func makeConverter(_ input: AVAudioFormat) -> AVAudioConverter? {
        let converter = newConverter(input, output)
        // FluidAudio's `.balanced`: flat to 7.5 kHz without the aliasing of the default.
        converter?.sampleRateConverterAlgorithm = AVSampleRateConverterAlgorithm_Mastering
        converter?.sampleRateConverterQuality = AVAudioQuality.medium.rawValue
        return converter
    }

    private func convert(_ input: AVAudioPCMBuffer) -> Bool {
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = input
        let ratio = output.sampleRate / input.format.sampleRate
        return pull(capacity: Int(Double(input.frameLength) * ratio) + 4096) { _, status in
            defer { pending = nil }
            status.pointee = pending == nil ? .noDataNow : .haveData
            return pending
        }
    }

    private func drain() {
        guard converter != nil else { return }
        let drained = pull(capacity: 4096) { _, status in
            status.pointee = .endOfStream
            return nil
        }
        if !drained { fail(problem) }
        converter = nil
    }

    private func pull(capacity: Int, from input: @escaping AVAudioConverterInputBlock) -> Bool {
        guard let converter,
              let out = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: AVAudioFrameCount(capacity)) else {
            problem = "no converter for this format"
            return false
        }
        while true {
            out.frameLength = 0
            var error: NSError?
            let status = converter.convert(to: out, error: &error, withInputFrom: input)
            guard status != .error else {
                problem = error?.localizedDescription ?? "unknown error"
                return false
            }
            if out.frameLength > 0 { deliver(out) }
            // Anything but a full buffer means it wants more input, or is done.
            if status != .haveData || out.frameLength == 0 { return true }
        }
    }

    private func deliver(_ buffer: AVAudioPCMBuffer) {
        guard let data = buffer.floatChannelData?[0] else { return }
        let chunk = Array(UnsafeBufferPointer(start: data, count: Int(buffer.frameLength)))
        guard !chunk.isEmpty else { return }
        delivered += chunk.count
        listener.samples(chunk)
        listener.level(rms(chunk[...]))
    }

    /// Once per engine, so dropped audio is visible without flooding the log.
    private func fail(_ reason: String) {
        guard !failureLogged else { return }
        failureLogged = true
        log("microphone audio dropped: \(reason)")
    }
}
