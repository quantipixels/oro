@preconcurrency import AVFoundation
import CoreAudio
import OroCore

/// What one dictation hears, and when its microphone starts and stops.
public struct MicListener: Sendable {
    public enum Event: Equatable, Sendable {
        /// An engine is about to start; sent again for a retry or a new device.
        case opening
        case started
        /// The session is being torn down, then has been.
        case closing, closed
        /// The session is now hearing another microphone, named here.
        case switched(String)
        /// No engine would work. The session is over: `failed` when it heard nothing,
        /// `cutShort` when it stopped part way and what it heard is worth keeping.
        case failed, cutShort
    }

    /// Mono audio at the rate `Microphone` was made with, in order. Comes from the
    /// audio thread, or from the microphone's queue for an engine's last samples.
    /// The buffer is only valid for the duration of the synchronous callback.
    let sampleBuffer: @Sendable (UnsafeBufferPointer<Float>) -> Void
    /// RMS of each of those chunks.
    let level: @Sendable (Float) -> Void
    /// Sent on the microphone's queue.
    let event: @Sendable (Event) -> Void

    public init(
        samples: @escaping @Sendable ([Float]) -> Void,
        level: @escaping @Sendable (Float) -> Void = { _ in },
        event: @escaping @Sendable (Event) -> Void = { _ in }
    ) {
        self.sampleBuffer = { samples(Array($0)) }
        self.level = level
        self.event = event
    }

    public init(
        sampleBuffer: @escaping @Sendable (UnsafeBufferPointer<Float>) -> Void,
        level: @escaping @Sendable (Float) -> Void = { _ in },
        event: @escaping @Sendable (Event) -> Void = { _ in }
    ) {
        self.sampleBuffer = sampleBuffer
        self.level = level
        self.event = event
    }
}

/// The microphone. Each dictation gets its own session and a new engine, so nothing
/// a device change left behind in an old one can reach the next. Between sessions
/// there is no engine, and so no orange dot.
///
/// Engines are started and stopped on a serial queue, never on the main thread:
/// starting one can block (a Bluetooth headset waking, say).
public final class Microphone: @unchecked Sendable {
    struct Timing {
        /// New engines allowed after one that would not start or did not last.
        var retries = 4
        var retryDelay: TimeInterval = 0.05
        /// How often a listening engine is checked for having stopped without a notice.
        var check: TimeInterval = 0.25
    }

    typealias MakeEngine = @Sendable (AudioDeviceID?) -> CaptureEngine

    let queue: DispatchQueue
    private let sampleRate: Int
    private let tailRule: ReleaseTail.Rule
    private let timing: Timing
    private let log: @Sendable (String) -> Void
    private let makeEngine: MakeEngine
    private let hardware: AudioHardware
    /// Read and changed only on `queue`.
    private var session: MicSession?

    public convenience init(queueLabel: String, sampleRate: Int, tailRule: ReleaseTail.Rule,
                            log: @escaping @Sendable (String) -> Void) {
        self.init(queueLabel: queueLabel, sampleRate: sampleRate, tailRule: tailRule, log: log, timing: Timing()) {
            SystemEngine(device: $0, log: log)
        }
    }

    init(queueLabel: String, sampleRate: Int, tailRule: ReleaseTail.Rule, log: @escaping @Sendable (String) -> Void,
         timing: Timing, hardware: AudioHardware = .system, makeEngine: @escaping MakeEngine) {
        self.hardware = hardware
        self.tailRule = tailRule
        queue = DispatchQueue(label: queueLabel, qos: .userInteractive)
        self.sampleRate = sampleRate
        self.timing = timing
        self.log = log
        self.makeEngine = makeEngine
    }

    /// The connected microphones. Listing them makes no engine and opens no input.
    public func inputs() -> [AudioInput] { hardware.inputs() }

    /// Starts listening without waiting for it, ending any earlier session first.
    /// `input` is a microphone's permanent id; nil, or one not connected, means the system's default.
    /// It is looked up for each engine, as its device number changes when it is plugged in again.
    /// One that keeps failing gives way to the default for the rest of the session.
    public func open(input: String? = nil, listener: MicListener) {
        queue.async { [self] in
            session?.end()
            session = MicSession(queue: queue, sampleRate: sampleRate, tailRule: tailRule, timing: timing, log: log,
                                 listener: listener, chosen: input, find: hardware.device(for:), makeEngine: makeEngine)
            session?.start()
        }
    }

    /// Calls `heard` on the main thread, once, when the audio captured up to `release` has arrived and
    /// ends in silence. It may never be called: the caller keeps its own limit.
    public func endTail(after release: TimeInterval, heard: @escaping @MainActor @Sendable () -> Void) {
        queue.async { [self] in
            session?.endTail(after: release) { DispatchQueue.main.async { heard() } }
        }
    }

    /// Stops listening. `then` runs on the main thread once the last samples have been delivered,
    /// without waiting for the engine to stop.
    public func close(then: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async { [self] in
            let handOver = { if let then { DispatchQueue.main.async { then() } } }
            if let session { session.end(handOver: handOver) } else { handOver() }
            session = nil
        }
    }
}

/// One dictation's listening. It may use several engines, one at a time: a new one
/// for each retry and device change, while the samples already delivered stay.
/// Used only on `queue`.
final class MicSession: @unchecked Sendable {
    private let queue: DispatchQueue
    private let sampleRate: Int
    private let tailRule: ReleaseTail.Rule
    private let timing: Microphone.Timing
    private let log: @Sendable (String) -> Void
    private let listener: MicListener
    /// The microphone engines are asked for; nil means the system's default.
    private var chosen: String?
    /// The device with that id, nil when it isn't connected.
    private let find: (String) -> AudioDeviceID?
    private let makeEngine: Microphone.MakeEngine
    private var engine: CaptureEngine?
    private var converter: TapConverter?
    private var ended = false
    /// New engines still allowed. Only an engine that worked gives them back, so a device
    /// that breaks each engine it is given runs out instead of going round for ever.
    private var triesLeft: Int
    private var heardAudio = false
    /// Hardware rate and tap format the running engine was tapped with.
    private var tapped: (hardware: Double, format: AVAudioFormat)?
    /// The microphone last heard, or before that the connected one that was chosen.
    private var heard: String?

    init(queue: DispatchQueue, sampleRate: Int, tailRule: ReleaseTail.Rule, timing: Microphone.Timing,
         log: @escaping @Sendable (String) -> Void, listener: MicListener, chosen: String?,
         find: @escaping (String) -> AudioDeviceID?, makeEngine: @escaping Microphone.MakeEngine) {
        self.queue = queue
        self.sampleRate = sampleRate
        self.tailRule = tailRule
        self.timing = timing
        self.log = log
        self.listener = listener
        self.chosen = chosen
        self.find = find
        self.makeEngine = makeEngine
        triesLeft = timing.retries
    }

    /// `handOver` runs when every sample is in, before the engine is stopped.
    func end(handOver: () -> Void = {}) {
        guard !ended else { return handOver() }
        ended = true
        listener.event(.closing)
        release(handOver: handOver)
        listener.event(.closed)
    }

    func start() {
        guard !ended else { return }
        listener.event(.opening)
        let begun = Date()
        let device = chosen.flatMap(find)
        if chosen != nil, device == nil { log("the chosen microphone isn't connected; using the default") }
        // Any other one that is then heard instead of a connected choice is announced.
        if heard == nil, device != nil { heard = chosen }
        let engine = makeEngine(device)
        self.engine = engine
        let format = engine.tapFormat
        let hardware = engine.hardwareSampleRate
        // A format with no channels or rate is what a changing device reports for a moment,
        // and installing a tap with it raises. So does one the hardware has moved on from.
        guard format.channelCount > 0, format.sampleRate > 0, format.sampleRate.isFinite else {
            return retry("microphone format not usable")
        }
        if hardware != format.sampleRate {
            let rates = "microphone runs at \(hardware) Hz but its tap at \(format.sampleRate) Hz"
            // Some device may always differ and still work, so the last try goes ahead.
            guard triesLeft == 0 else { return retry(rates) }
            log("\(rates); trying it anyway")
        }
        tapped = (hardware, format)
        let converter = TapConverter(sampleRate: sampleRate, tailRule: tailRule, log: log, listener: listener)
        self.converter = converter
        engine.observeChanges { [weak self, weak engine, queue] in
            queue.async { [weak self, weak engine] in
                // By identity: a late notice from an engine already replaced does nothing.
                guard let self, let engine, engine === self.engine else { return }
                // Opening a headset's microphone sends a notice too (AirPods change profile), and a
                // new engine would set it off again. An engine the change did not touch is kept.
                // A kept engine may be on another device now, with another delay.
                guard !self.stillFits(engine) else {
                    converter.setLatency(engine.inputLatency)
                    self.note(engine.input)
                    return
                }
                self.replace("input device changed while listening")
            }
        }
        do {
            try engine.start { converter.feed($0, at: $1) }
        } catch {
            return retry("microphone would not start: \(error.localizedDescription)")
        }
        converter.setLatency(engine.inputLatency)
        listener.event(.started)
        note(engine.input)
        let took = Date().timeIntervalSince(begun)
        if took > 0.1 { log(String(format: "microphone took %.2fs to start", took)) }
        watch(engine)
    }

    /// Says so when the microphone is not the one heard before. The system's first one is just noted.
    private func note(_ input: (id: String, name: String)?) {
        guard let input else { return }
        if let heard, heard != input.id { listener.event(.switched(input.name)) }
        heard = input.id
    }

    /// The latency is read again first: the default input may have moved to a slower microphone with
    /// no notice handled yet. Read here on the queue, outside the converter's lock.
    func endTail(after release: TimeInterval, heard: @escaping @Sendable () -> Void) {
        guard let engine, let converter else { return }
        converter.extendLatency(to: engine.inputLatency)
        converter.await(release, heard: heard)
    }

    private func stillFits(_ engine: CaptureEngine) -> Bool {
        guard let tapped, engine.isRunning else { return false }
        return engine.hardwareSampleRate == tapped.hardware && engine.tapFormat == tapped.format
    }

    private func retry(_ reason: String) {
        release()
        if triesLeft == 0, chosen != nil {
            log("the chosen microphone doesn't work; using the default")
            chosen = nil
            triesLeft = timing.retries + 1  // the default's first engine, then its retries
        }
        guard triesLeft > 0 else {
            log("\(reason); giving up")
            ended = true
            listener.event(heardAudio ? .cutShort : .failed)
            return
        }
        log("\(reason) (\(triesLeft) retries left)")
        triesLeft -= 1
        queue.asyncAfter(deadline: .now() + timing.retryDelay) { [weak self] in
            self?.start()
        }
    }

    /// An engine that delivered half a second did its job: its successor starts at once with
    /// every try back. One that did not counts as a failed try.
    private func replace(_ reason: String) {
        guard release() >= sampleRate / 2 else { return retry(reason) }
        log("\(reason); starting a new engine")
        triesLeft = timing.retries
        start()
    }

    /// An engine can stop without a notice, which would leave the rest of the dictation unheard.
    private func watch(_ engine: CaptureEngine) {
        queue.asyncAfter(deadline: .now() + timing.check) { [weak self, weak engine] in
            guard let self, let engine, engine === self.engine else { return }
            if engine.isRunning { watch(engine) } else { replace("microphone stopped") }
        }
    }

    /// Takes the converter's last samples, after which the engine's buffers add nothing, then stops
    /// the engine and lets both go. Returns how many samples that engine delivered.
    @discardableResult
    private func release(handOver: () -> Void = {}) -> Int {
        let delivered = converter?.finish() ?? 0
        if delivered > 0 { heardAudio = true }
        handOver()
        engine?.stop()
        engine = nil
        converter = nil
        tapped = nil
        return delivered
    }
}
