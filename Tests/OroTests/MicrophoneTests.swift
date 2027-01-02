import AVFoundation
import CoreAudio
import FluidAudio
import XCTest
import OroCore
@testable import OroMac

/// Stands in for an audio engine: no microphone, no hardware.
private final class FakeEngine: CaptureEngine, @unchecked Sendable {
    struct Spec {
        var rate = 16_000.0
        var channels: AVAudioChannelCount = 1
        var hardware: Double?  // differs from `rate` on a stale engine
        var startFails = false
        var noticeOnStart = false  // a headset changing profile as the microphone opens
        var stopsOnStart = false   // stops itself and says so
        var latency: TimeInterval? = 0
        var input: (id: String, name: String)? = ("built-in", "Built-in Microphone")
    }

    var spec: Spec
    private let index: Int
    private unowned let rig: Rig
    var isRunning = false

    init(_ spec: Spec, index: Int, rig: Rig) {
        self.spec = spec
        self.index = index
        self.rig = rig
    }

    var hardwareSampleRate: Double { spec.hardware ?? spec.rate }
    var tapFormat: AVAudioFormat { format(spec.rate, spec.channels) }
    var inputLatency: TimeInterval? { spec.latency }
    var input: (id: String, name: String)? { spec.input }
    func observeChanges(_ handler: @escaping @Sendable () -> Void) { rig.notices[index] = handler }

    func start(tap: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) throws {
        rig.taps[index] = tap  // kept after the engine goes, to play a late buffer
        if spec.startFails { throw NSError(domain: "fake", code: 1) }
        isRunning = !spec.stopsOnStart
        if spec.noticeOnStart || spec.stopsOnStart { rig.notices[index]?() }
    }

    func stop() {
        isRunning = false
        rig.stopping?()
    }
}

/// A microphone made of fake engines, and everything they were asked to do.
private final class Rig: @unchecked Sendable {
    private struct Weak { weak var engine: FakeEngine? }
    private var made: [Weak] = []
    var taps: [Int: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void] = [:]
    var stopping: (() -> Void)?
    var notices: [Int: @Sendable () -> Void] = [:]
    /// The engine the nth request gets.
    var spec: (Int) -> FakeEngine.Spec = { _ in .init() }
    /// The device number each engine was asked for, and what is plugged in.
    private(set) var asked: [AudioDeviceID?] = []
    var plugged: [AudioInput] = []
    private(set) var microphone: Microphone!

    init(retryDelay: TimeInterval = 0.001, check: TimeInterval = 60) {
        microphone = Microphone(queueLabel: "test", sampleRate: 16_000, tailRule: rule, log: { _ in },
                                timing: .init(retries: 4, retryDelay: retryDelay, check: check),
                                hardware: AudioHardware(inputs: { [unowned self] in plugged }, defaultInput: { 1 })) { [unowned self] device in
            asked.append(device)
            let engine = FakeEngine(spec(made.count), index: made.count, rig: self)
            made.append(Weak(engine: engine))
            return engine
        }
    }

    /// Waits for what is already on the microphone's queue.
    func settle() { microphone.queue.sync {} }
    var count: Int { microphone.queue.sync { made.count } }
    var alive: Int { microphone.queue.sync { made.filter { $0.engine != nil }.count } }
    func engine(_ index: Int) -> FakeEngine? { microphone.queue.sync { made[index].engine } }
    func delay(_ index: Int, by latency: TimeInterval?) { microphone.queue.sync { made[index].engine?.spec.latency = latency } }
    /// Stops the nth engine with no notice.
    func halt(_ index: Int) { microphone.queue.sync { made[index].engine?.isRunning = false } }
    /// The device moves the nth engine's hardware to another rate while it runs.
    func move(_ index: Int, to rate: Double) { microphone.queue.sync { made[index].engine?.spec.hardware = rate } }
    /// The default input moves to another device, which the nth engine follows.
    func use(_ index: Int, _ input: (id: String, name: String)) {
        microphone.queue.sync { made[index].engine?.spec.input = input }
    }
    /// A device change that stops the nth engine, then its notice.
    func change(_ index: Int) {
        halt(index)
        notify(index)
    }
    func tapped(_ index: Int) -> Bool { microphone.queue.sync { taps[index] != nil } }

    /// Plays a buffer into the nth engine's tap, as the audio thread would.
    func play(_ index: Int, _ buffer: AVAudioPCMBuffer, at time: AVAudioTime = captured(0)) {
        microphone.queue.sync { taps[index] }?(buffer, time)
    }

    /// Half a buffer at the model's rate, all one level.
    func speak(_ index: Int, _ level: Float = 0.3) {
        play(index, pcm(16_000, 512) { _, _ in level })
    }

    /// The nth engine's configuration-change notice, as AVAudioEngine would post it.
    func notice(_ index: Int) -> @Sendable () -> Void { microphone.queue.sync { notices[index]! } }

    /// Over half a second, so that a new engine replaces this one at once.
    func speakAWhile(_ index: Int) {
        for _ in 0..<16 { speak(index) }
    }

    func notify(_ index: Int) {
        notice(index)()
        settle()
    }
}

private let rule = ReleaseTail.Rule(quiet: 0.15, belowPeak: 35, ceiling: -45)

/// A capture time `seconds` on the host clock.
private func captured(_ seconds: TimeInterval) -> AVAudioTime {
    AVAudioTime(hostTime: AVAudioTime.hostTime(forSeconds: seconds))
}

private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var audio: [Float] = []
    private var seen: [MicListener.Event] = []
    var samples: [Float] { lock.withLock { audio } }
    var switches: [String] {
        lock.withLock { seen.compactMap { if case .switched(let name) = $0 { name } else { nil } } }
    }
    func count(_ event: MicListener.Event) -> Int { lock.withLock { seen.filter { $0 == event }.count } }
    var listener: MicListener {
        MicListener(samples: { chunk in self.lock.withLock { self.audio += chunk } },
                    event: { event in self.lock.withLock { self.seen.append(event) } })
    }
}

private func format(_ rate: Double, _ channels: AVAudioChannelCount) -> AVAudioFormat {
    if channels <= 2 { return AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels)! }
    let layout = AVAudioChannelLayout(layoutTag: kAudioChannelLayoutTag_DiscreteInOrder | channels)!
    return AVAudioFormat(standardFormatWithSampleRate: rate, channelLayout: layout)
}

private func pcm(_ rate: Double, _ frames: Int, channels: AVAudioChannelCount = 1,
                 _ value: (_ channel: Int, _ frame: Int) -> Float) -> AVAudioPCMBuffer {
    let buffer = AVAudioPCMBuffer(pcmFormat: format(rate, channels), frameCapacity: AVAudioFrameCount(frames))!
    buffer.frameLength = AVAudioFrameCount(frames)
    for channel in 0..<Int(channels) {
        for frame in 0..<frames { buffer.floatChannelData![channel][frame] = value(channel, frame) }
    }
    return buffer
}

private func tone(_ hertz: Double, rate: Double, at frame: Int) -> Float {
    Float(0.5 * sin(2 * .pi * hertz * Double(frame) / rate))
}

private final class Calls: @unchecked Sendable { var count = 0 }

private final class Order: @unchecked Sendable {
    private let lock = NSLock()
    private var seen: [String] = []
    var all: [String] { lock.withLock { seen } }
    func add(_ step: String) { lock.withLock { seen.append(step) } }
}

private let uneven = [2048, 317, 1024, 4096, 1, 733, 2048]
private let long = Array([[Int]](repeating: uneven, count: 5).joined())  // over half a second at 96 kHz

final class MicrophoneTests: XCTestCase {
    // MARK: The chosen microphone

    private func usb(_ device: AudioDeviceID) -> AudioInput { AudioInput(id: "usb", device: device, name: "USB", kind: .other) }

    func testTheChosenMicrophoneIsFoundAgainForEachEngine() {
        let rig = Rig()
        rig.plugged = [usb(7)]
        rig.microphone.open(input: "usb", listener: MicListener(samples: { _ in }))
        rig.settle()
        rig.plugged = [usb(9)]  // back under another number
        rig.speakAWhile(0)
        rig.change(0)
        rig.microphone.open(input: "usb", listener: MicListener(samples: { _ in }))
        rig.settle()
        XCTAssertEqual(rig.asked, [7, 9, 9])
    }

    func testAMissingMicrophoneUsesTheSystemsInput() {
        let rig = Rig()
        rig.microphone.open(input: "usb", listener: MicListener(samples: { _ in }))
        rig.settle()
        rig.plugged = [usb(7)]  // kept as the choice, so the next take has it
        rig.microphone.open(input: "usb", listener: MicListener(samples: { _ in }))
        rig.settle()
        XCTAssertEqual(rig.asked, [nil, 7])
    }

    func testAChosenMicrophoneThatWontStartGivesWayToTheSystemsInput() {
        let rig = Rig()
        rig.plugged = [usb(7)]
        rig.spec = { $0 < 5 ? .init(startFails: true, input: ("usb", "USB")) : .init() }
        let heard = Heard()
        rig.microphone.open(input: "usb", listener: heard.listener)
        pause(0.2)
        rig.speak(5)
        XCTAssertEqual(rig.asked, [7, 7, 7, 7, 7, nil])
        XCTAssertEqual(heard.count(.failed), 0)
        XCTAssertEqual(heard.count(.started), 1)
        XCTAssertEqual(heard.switches, ["Built-in Microphone"])
    }

    func testAnotherMicrophoneInPlaceOfAConnectedChoiceIsAnnouncedOnce() {
        let rig = Rig()
        rig.plugged = [usb(7)]
        let heard = Heard()  // the engine refuses the device and takes the system's input
        rig.microphone.open(input: "usb", listener: heard.listener)
        rig.settle()
        rig.speakAWhile(0)
        rig.change(0)
        XCTAssertEqual(rig.count, 2)
        XCTAssertEqual(heard.switches, ["Built-in Microphone"])

        rig.spec = { _ in .init(input: ("usb", "USB")) }
        let working = Heard()
        rig.microphone.open(input: "usb", listener: working.listener)
        rig.settle()
        XCTAssertEqual(working.count(.started), 1)
        XCTAssertEqual(working.switches, [], "the chosen one itself")
    }

    func testAnUnpluggedChoiceIsNotAnnounced() {
        let rig = Rig()
        rig.spec = { $0 < 5 ? .init(startFails: true) : .init() }
        let heard = Heard()
        rig.microphone.open(input: "usb", listener: heard.listener)
        pause(0.2)
        XCTAssertEqual(heard.count(.started), 1)
        XCTAssertEqual(heard.switches, [])
    }

    func testTheSystemsInputFailingAfterAnUnplugIsNotAnnouncedAgain() {
        let rig = Rig()
        rig.plugged = [usb(7)]
        rig.spec = { $0 == 0 ? .init(input: ("usb", "USB")) : (2...6).contains($0) ? .init(startFails: true) : .init() }
        let heard = Heard()
        rig.microphone.open(input: "usb", listener: heard.listener)
        rig.settle()
        rig.speakAWhile(0)
        rig.plugged = []
        rig.change(0)
        rig.speakAWhile(1)
        rig.change(1)
        pause(0.2)
        XCTAssertEqual(rig.count, 8)
        XCTAssertEqual(heard.count(.started), 3)
        XCTAssertEqual(heard.switches, ["Built-in Microphone"])
    }

    func testNeitherMicrophoneWorkingFailsOnce() {
        let rig = Rig()
        rig.plugged = [usb(7)]
        rig.spec = { _ in .init(startFails: true) }
        let heard = Heard()
        rig.microphone.open(input: "usb", listener: heard.listener)
        pause(0.3)
        XCTAssertEqual(rig.asked, [7, 7, 7, 7, 7, nil, nil, nil, nil, nil])
        XCTAssertEqual(heard.count(.failed), 1)
    }

    func testAChoiceMadeDuringATakeWaitsForTheNext() {
        let rig = Rig()
        rig.plugged = [usb(7), AudioInput(id: "built-in", device: 3, name: "Built-in", kind: .builtIn)]
        var chosen = "usb"
        rig.microphone.open(input: chosen, listener: MicListener(samples: { _ in }))
        rig.settle()
        chosen = "built-in"
        rig.speakAWhile(0)
        rig.change(0)
        XCTAssertEqual(rig.asked, [7, 7])
        rig.microphone.open(input: chosen, listener: MicListener(samples: { _ in }))
        rig.settle()
        XCTAssertEqual(rig.asked, [7, 7, 3])
    }

    func testListingMicrophonesMakesNoEngine() {
        let rig = Rig()
        rig.plugged = [usb(7)]
        XCTAssertEqual(rig.microphone.inputs(), [usb(7)])
        XCTAssertEqual(rig.count, 0)
    }

    private func close(_ rig: Rig) {
        let done = expectation(description: "closed")
        rig.microphone.close { done.fulfill() }
        wait(for: [done], timeout: 2)
        rig.settle()
    }

    private func pause(_ seconds: TimeInterval) {
        let passed = expectation(description: "time passed")
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { passed.fulfill() }
        wait(for: [passed], timeout: seconds + 2)
    }

    func testAnotherMicrophoneMidDictationIsSaidOnceByName() {
        let rig = Rig(), heard = Heard()
        rig.spec = { $0 == 0 ? .init() : .init(input: ("usb", "USB Microphone")) }
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        XCTAssertEqual(heard.switches, [], "not at the start of a take")
        rig.speakAWhile(0)
        rig.change(0)  // unplugged: a new engine, on the other device
        rig.settle()
        XCTAssertEqual(heard.switches, ["USB Microphone"])
        rig.notify(1)  // a notice that changes nothing
        XCTAssertEqual(heard.switches, ["USB Microphone"])
        rig.use(1, ("headset", "Headset"))
        rig.notify(1)  // the engine is kept, on another device
        XCTAssertEqual(heard.switches, ["USB Microphone", "Headset"])
        close(rig)
    }

    func testANewEngineOnTheSameMicrophoneSaysNothing() {
        let rig = Rig(), heard = Heard()
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.speakAWhile(0)
        rig.change(0)
        rig.settle()
        XCTAssertEqual(rig.count, 2)
        XCTAssertEqual(heard.switches, [])
        close(rig)
    }

    /// Each engine plays its own level, so a lost or reordered span shows.
    func testFiftyDeviceSwitchesLoseNoAudio() {
        let rates = [96_000.0, 48_000, 44_100, 24_000]
        let rig = Rig(), heard = Heard()
        rig.spec = { .init(rate: rates[$0 % 4], channels: $0 % 8 < 4 ? 1 : 2) }
        rig.microphone.open(listener: heard.listener)
        var spans: [(level: Float, length: Double)] = []
        for index in 0...50 {
            rig.settle()
            let level = 0.1 + Float(index) * 0.01
            let spec = rig.engine(index)!.spec
            for frames in long {
                rig.play(index, pcm(spec.rate, frames, channels: spec.channels) { channel, _ in channel == 0 ? level : -0.9 })
            }
            spans.append((level, Double(long.reduce(0, +)) * 16_000 / spec.rate))
            if index < 50 { rig.change(index) }
        }
        close(rig)
        XCTAssertEqual(rig.count, 51)

        let samples = heard.samples
        let expected = spans.reduce(0) { $0 + $1.length }
        // Each engine gives a whole number of samples, so each can differ by up to one.
        XCTAssertEqual(Double(samples.count), expected, accuracy: 51)
        var start = 0.0
        for (index, span) in spans.enumerated() {
            // Away from the edges, where the rate filter rings at a step.
            let first = Int(start) + 64, last = Int(start + span.length) - 64
            start += span.length
            guard last <= samples.count else { return XCTFail("span \(index) is missing") }
            let worst = samples[first..<last].map { abs($0 - span.level) }.max()!
            XCTAssertLessThan(worst, 0.004, "span \(index)")
        }
    }

    private func heardTone(_ hertz: Double, rate: Double, chunks: [Int]) -> [Float] {
        let rig = Rig(), heard = Heard()
        rig.spec = { _ in .init(rate: rate) }
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        var offset = 0
        for frames in chunks {
            rig.play(0, pcm(rate, frames) { tone(hertz, rate: rate, at: offset + $1) })
            offset += frames
        }
        close(rig)
        return heard.samples
    }

    func testUnevenChunksSoundLikeOneConversion() throws {
        let chunks = uneven + uneven + uneven
        let frames = chunks.reduce(0, +)
        for rate in [96_000.0, 48_000, 44_100, 24_000] {
            let streamed = heardTone(1_000, rate: rate, chunks: chunks)
            let whole = try AudioConverter().resampleBuffer(pcm(rate, frames) { tone(1_000, rate: rate, at: $1) })
            XCTAssertEqual(Double(streamed.count), Double(whole.count), accuracy: 1, "\(rate)")
            let worst = zip(streamed, whole).map { abs($0 - $1) }.max()!
            XCTAssertLessThan(worst, 0.001, "\(rate)")
        }
    }

    /// A tone the model's rate cannot hold must not come back as a lower one.
    func testToneAboveEightKilohertzIsRemoved() throws {
        func decibels(_ samples: [Float]) -> Double {
            let middle = samples[200..<(samples.count - 200)]
            let power = middle.reduce(0) { $0 + Double($1 * $1) } / Double(middle.count)
            return 10 * log10(max(power, 1e-20) / 0.125)  // a 0.5 sine has power 0.125
        }
        for hertz in [9_000.0, 10_000, 12_000] {
            let new = decibels(heardTone(hertz, rate: 48_000, chunks: Array(repeating: 2048, count: 12)))
            XCTAssertLessThan(new, -40, "\(hertz)")
        }
    }

    func testOneOrTwoChannelsGiveTheFirstAndMoreAreAveraged() {
        for (channels, expected) in [(AVAudioChannelCount(2), Float(0.4)), (4, 0.25)] {
            let rig = Rig(), heard = Heard()
            rig.spec = { _ in .init(channels: channels) }
            rig.microphone.open(listener: heard.listener)
            rig.settle()
            rig.play(0, pcm(16_000, 512, channels: channels) { channel, _ in [0.4, 0, 0.2, 0.4][channel] })
            close(rig)
            XCTAssertEqual(heard.samples.count, 512)
            XCTAssertEqual(heard.samples.first ?? 0, expected, accuracy: 0.001)
        }
    }

    func testAnEngineLeftAtAStaleRateIsReplacedWithoutATap() {
        let rig = Rig(), heard = Heard()
        // Heard on a good engine, then the device changes and the next one is stale.
        rig.spec = { .init(hardware: $0 == 1 ? 48_000 : nil) }
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.speak(0, 0.1)
        rig.change(0)
        pause(0.05)
        XCTAssertEqual(rig.count, 3)
        XCTAssertFalse(rig.tapped(1), "no tap on the stale engine")
        rig.speak(2, 0.2)
        close(rig)
        XCTAssertEqual(heard.samples, [Float](repeating: 0.1, count: 512) + [Float](repeating: 0.2, count: 512))
        XCTAssertEqual(heard.count(.failed), 0)
    }

    func testAnEngineThatWillNotStartIsReplaced() {
        let rig = Rig(), heard = Heard()
        rig.spec = { .init(startFails: $0 == 0) }
        rig.microphone.open(listener: heard.listener)
        pause(0.05)
        rig.speak(1)
        close(rig)
        XCTAssertEqual(rig.count, 2)
        XCTAssertEqual(heard.samples.count, 512)
    }

    func testEveryTryFailingReportsOnceAndLeavesNoEngine() {
        let rig = Rig(), heard = Heard()
        rig.spec = { _ in .init(channels: 1, startFails: true) }
        rig.microphone.open(listener: heard.listener)
        pause(0.1)
        XCTAssertEqual(rig.count, 5)
        XCTAssertEqual(rig.alive, 0)
        close(rig)
        XCTAssertEqual(heard.count(.failed), 1)
        XCTAssertEqual(heard.count(.closing), 0)
    }

    func testAnEngineThatStoppedWithoutANoticeIsReplaced() {
        let rig = Rig(check: 0.02), heard = Heard()
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.speak(0)
        rig.halt(0)
        pause(0.1)
        XCTAssertEqual(rig.count, 2)
        rig.speak(1)
        close(rig)
        XCTAssertEqual(heard.samples.count, 1024)
        XCTAssertEqual(rig.alive, 0)
    }

    func testANoticeWithAHealthyEngineKeepsIt() {
        let rig = Rig(), heard = Heard()
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.notify(0)
        pause(0.05)
        rig.speak(0)
        close(rig)
        XCTAssertEqual(rig.count, 1)
        XCTAssertEqual(heard.samples.count, 512)
    }

    func testAnEngineThatSendsANoticeOnEveryStartSettles() {
        let rig = Rig(), heard = Heard()
        rig.spec = { _ in .init(noticeOnStart: true) }
        rig.microphone.open(listener: heard.listener)
        pause(0.1)
        XCTAssertEqual(rig.count, 1)
        close(rig)
    }

    func testARunningEngineWhoseHardwareMovedIsReplaced() {
        let rig = Rig(), heard = Heard()
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.speak(0, 0.1)
        rig.move(0, to: 48_000)
        rig.notify(0)
        pause(0.05)
        rig.speak(1, 0.2)
        close(rig)
        XCTAssertEqual(rig.count, 2)
        XCTAssertEqual(heard.samples.count, 1024)
    }

    func testAnEngineThatStopsOnEveryStartGivesUpAndKeepsTheAudio() {
        let rig = Rig(), heard = Heard()
        rig.spec = { .init(stopsOnStart: $0 > 0) }
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.speak(0)
        rig.change(0)
        pause(0.2)
        XCTAssertEqual(rig.count, 5)
        XCTAssertEqual(rig.alive, 0)
        XCTAssertEqual(heard.count(.cutShort), 1, "what was heard gets written")
        XCTAssertEqual(heard.count(.failed), 0, "which would drop the take")
        XCTAssertEqual(heard.samples.count, 512)
        close(rig)
    }

    func testADeviceWhoseRatesAlwaysDifferIsTappedOnTheLastTry() {
        let rig = Rig(), heard = Heard()
        rig.spec = { _ in .init(hardware: 48_000) }
        rig.microphone.open(listener: heard.listener)
        pause(0.1)
        XCTAssertEqual(rig.count, 5)
        XCTAssertEqual((0..<4).filter { rig.tapped($0) }, [], "earlier tries refuse")
        guard rig.tapped(4) else { return XCTFail("the last try installs the tap") }
        rig.speak(4)
        rig.notify(4)  // unchanged, so kept
        pause(0.05)
        close(rig)
        XCTAssertEqual(rig.count, 5)
        XCTAssertEqual(heard.samples.count, 512)
        XCTAssertEqual(heard.count(.failed), 0)
    }

    func testCloseDuringAPendingRetryOpensNothingMore() {
        let rig = Rig(retryDelay: 0.05), heard = Heard()
        rig.spec = { _ in .init(hardware: 0) }
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        let calls = Calls()
        rig.microphone.close { calls.count += 1 }
        pause(0.15)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(rig.count, 1)
        XCTAssertEqual(rig.alive, 0)
        XCTAssertEqual(heard.count(.failed), 0)
    }

    func testANewTakeDuringAPendingRetryGetsItsOwnEngineOnly() {
        let rig = Rig(retryDelay: 0.05), first = Heard(), second = Heard()
        rig.spec = { .init(hardware: $0 == 0 ? 0 : nil) }
        rig.microphone.open(listener: first.listener)
        rig.microphone.open(listener: second.listener)
        pause(0.15)
        XCTAssertEqual(rig.count, 2)
        rig.speak(1)
        close(rig)
        XCTAssertEqual(first.samples.count, 0)
        XCTAssertEqual(second.samples.count, 512)
        XCTAssertEqual(rig.alive, 0)
    }

    func testCloseDuringASwitchLeavesNoEngine() {
        let rig = Rig(), heard = Heard()
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.speak(0)
        rig.halt(0)
        rig.notice(0)()  // the switch is queued, not yet done
        let calls = Calls()
        rig.microphone.close { calls.count += 1 }
        pause(0.05)
        XCTAssertEqual(calls.count, 1)
        XCTAssertEqual(rig.alive, 0)
        XCTAssertEqual(heard.samples.count, 512)
        XCTAssertEqual(heard.count(.closed), 1)
    }

    func testLateNoticesAndBuffersFromOldEnginesDoNothing() {
        let rig = Rig(), first = Heard(), second = Heard()
        rig.microphone.open(listener: first.listener)
        rig.settle()
        rig.change(0)
        pause(0.05)
        rig.notify(0)  // the old engine again
        XCTAssertEqual(rig.count, 2)
        rig.speak(0)
        XCTAssertEqual(first.samples.count, 0, "a replaced engine adds nothing")
        rig.microphone.open(listener: second.listener)
        rig.settle()
        rig.notify(1)
        rig.speak(1)
        XCTAssertEqual(rig.count, 3)
        XCTAssertEqual(first.samples.count + second.samples.count, 0)
        XCTAssertEqual(rig.alive, 1)
        close(rig)
        rig.notify(2)
        rig.speak(2)
        XCTAssertEqual(rig.count, 3)
        XCTAssertEqual(second.samples.count, 0)
        XCTAssertEqual(rig.alive, 0)
    }

    /// The tail's answer, after a tenth of a second for it to reach the main thread.
    private func answers(_ rig: Rig, release: TimeInterval, then feed: () -> Void) -> Int {
        let calls = Calls()
        rig.microphone.endTail(after: release) { calls.count += 1 }
        rig.settle()
        feed()
        pause(0.1)
        return calls.count
    }

    /// Speech, then `quiet` blocks of 100 ms of silence, the first block captured at `from`.
    private func say(_ rig: Rig, from: TimeInterval, quiet: Int, engine: Int = 0,
                     time: (TimeInterval) -> AVAudioTime = captured) {
        for block in 0...quiet {
            rig.play(engine, pcm(16_000, 1600) { _, _ in block == 0 ? 0.3 : 0 }, at: time(from + Double(block) / 10))
        }
    }

    func testTheTailIsHeardOutOnlyOnceAudioUpToTheReleaseEndsInSilence() {
        let rig = Rig(), heard = Heard()
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        XCTAssertEqual(answers(rig, release: 100.35) { say(rig, from: 100, quiet: 2) }, 0, "captured up to 100.3")
        let calls = answers(rig, release: 100.35) {
            for start in [100.3, 100.4] { rig.play(0, pcm(16_000, 1600) { _, _ in 0 }, at: captured(start)) }
        }
        XCTAssertEqual(calls, 1, "once, however much more arrives")
        XCTAssertEqual(answers(rig, release: 100.45) {}, 1, "already heard out")
        close(rig)
    }

    func testALatencyThatGrewOrIsNoLongerTrustedCountsAtTheRelease() {
        for latest in [0.2, nil] as [TimeInterval?] {
            let rig = Rig(), heard = Heard()
            rig.microphone.open(listener: heard.listener)
            rig.settle()
            rig.delay(0, by: latest)
            XCTAssertEqual(answers(rig, release: 100.3) { say(rig, from: 100, quiet: 3) }, 0, "\(String(describing: latest))")
            close(rig)
        }
    }

    func testALatencyThatShrankWithNoNoticeDoesNotCountAtTheRelease() {
        for slow in [0.2, nil] as [TimeInterval?] {
            let rig = Rig(), heard = Heard()
            rig.spec = { _ in .init(latency: slow) }
            rig.microphone.open(listener: heard.listener)
            rig.settle()
            rig.delay(0, by: 0)
            XCTAssertEqual(answers(rig, release: 100.3) { say(rig, from: 100, quiet: 3) }, 0, "\(String(describing: slow))")
            close(rig)
        }
    }

    func testBuffersWithoutAHostTimeNeverEndTheTail() {
        let rig = Rig(), heard = Heard()
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        let calls = answers(rig, release: 0) {
            say(rig, from: 100, quiet: 3) { AVAudioTime(sampleTime: AVAudioFramePosition($0 * 16_000), atRate: 16_000) }
        }
        XCTAssertEqual(calls, 0)
        close(rig)
    }

    /// A slow microphone's silence may be the pause before a last word still on its way.
    func testALateInputMustBeHeardThatMuchFurther() {
        for (latency, ends) in [(0.0, 1), (0.2, 0), (nil, 0)] as [(TimeInterval?, Int)] {
            let rig = Rig(), heard = Heard()
            rig.spec = { _ in .init(latency: latency) }
            rig.microphone.open(listener: heard.listener)
            rig.settle()
            XCTAssertEqual(answers(rig, release: 100.25) { say(rig, from: 100, quiet: 2) }, ends, "\(String(describing: latency))")
            close(rig)
        }
    }

    func testANewEngineOrDeviceUsesItsOwnLatency() {
        let rig = Rig(), heard = Heard()
        rig.spec = { .init(latency: $0 == 0 ? 0 : 0.2) }
        rig.microphone.open(listener: heard.listener)
        rig.settle()
        rig.change(0)
        pause(0.05)
        XCTAssertEqual(answers(rig, release: 100.25) { say(rig, from: 100, quiet: 2, engine: 1) }, 0, "the new engine's")
        rig.delay(1, by: 0)
        XCTAssertEqual(answers(rig, release: 100.25) { rig.notify(1) }, 1, "the kept engine's, read again")
        XCTAssertEqual(rig.count, 2)
        close(rig)
    }

    func testOnlyAWiredInputsSensibleLatencyIsBelieved() {
        let latency = SystemEngine.trustedLatency
        XCTAssertEqual(latency(kAudioDeviceTransportTypeBuiltIn, 2988, 96_000) ?? -1, 0.031125, accuracy: 0.000_001)
        XCTAssertNotNil(latency(kAudioDeviceTransportTypeUSB, 0, 48_000))
        for transport in [kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE,
                          kAudioDeviceTransportTypeAggregate, kAudioDeviceTransportTypeVirtual,
                          kAudioDeviceTransportTypeAirPlay, kAudioDeviceTransportTypeUnknown] {
            XCTAssertNil(latency(transport, 100, 48_000), "\(transport)")
        }
        for (frames, rate) in [(-1.0, 48_000.0), (.nan, 48_000), (.infinity, 48_000), (48_000, 48_000), (100, 0), (100, -1), (100, .nan)] {
            XCTAssertNil(latency(kAudioDeviceTransportTypeBuiltIn, frames, rate), "\(frames) at \(rate)")
        }
    }

    /// Writing must not wait for the engine to stop.
    func testTheTakeIsHandedOverBeforeTheEngineStops() {
        for rate in [16_000.0, 48_000] {
            let rig = Rig(), heard = Heard(), order = Order()
            rig.spec = { _ in .init(rate: rate) }
            rig.microphone.open(listener: heard.listener)
            rig.settle()
            rig.play(0, pcm(rate, 4800) { _, _ in 0.2 })
            let handedOver = DispatchSemaphore(value: 0), done = expectation(description: "handed over")
            rig.stopping = {
                _ = handedOver.wait(timeout: .now() + 1)
                order.add("stop")
                rig.taps[0]?(pcm(rate, 4800) { _, _ in 0.9 }, captured(1))  // a late buffer
            }
            let atHandOver = Calls()
            rig.microphone.close {
                atHandOver.count = heard.samples.count
                order.add("then")
                handedOver.signal()
                done.fulfill()
            }
            wait(for: [done], timeout: 3)
            rig.settle()
            XCTAssertEqual(order.all, ["then", "stop"])
            XCTAssertEqual(atHandOver.count, Int(4800 * 16_000 / rate), "every sample is in at hand-over")
            XCTAssertEqual(heard.samples.count, atHandOver.count, "and nothing is added after it")
        }
    }

    func testAnUnusableFormatIsNeverTapped() {
        for (rate, channels) in [(16_000.0, AVAudioChannelCount(0)), (0, 1), (.infinity, 1), (.nan, 1)] {
            let rig = Rig(), heard = Heard()
            rig.spec = { _ in .init(rate: rate, channels: channels) }
            rig.microphone.open(listener: heard.listener)
            pause(0.1)
            XCTAssertEqual(rig.count, 5, "\(rate) \(channels)")
            XCTAssertFalse((0..<5).contains { rig.tapped($0) }, "\(rate) \(channels)")
            XCTAssertEqual(heard.count(.failed), 1)
        }
    }

    private func converter(_ heard: Heard, failures: Int = 0) -> TapConverter {
        var left = failures
        return TapConverter(sampleRate: 16_000, tailRule: rule, log: { _ in }, listener: heard.listener) {
            left -= 1
            return left >= 0 ? nil : AVAudioConverter(from: $0, to: $1)
        }
    }

    func testAChangeToTheModelsRateKeepsTheOrder() {
        let heard = Heard(), tap = converter(heard)
        tap.feed(pcm(48_000, 4800) { _, _ in 0.1 }, at: captured(0))
        tap.feed(pcm(16_000, 1600) { _, _ in 0.5 }, at: captured(0.1))
        _ = tap.finish()
        XCTAssertEqual(heard.samples.count, 3200)
        XCTAssertEqual(Array(heard.samples.suffix(1600)), [Float](repeating: 0.5, count: 1600))
    }

    func testABufferThatFailsToConvertIsTriedOnceMore() {
        for (failures, expected) in [(1, 1600), (2, 0)] {
            let heard = Heard(), tap = converter(heard, failures: failures)
            tap.feed(pcm(48_000, 4800) { _, _ in 0.1 }, at: captured(0))
            _ = tap.finish()
            XCTAssertEqual(heard.samples.count, expected, "\(failures) failures")
        }
    }

    func testTapConverterReusesBuffersWithSampleBufferListener() {
        final class Collector: @unchecked Sendable {
            var samples: [Float] = []
            var levels: [Float] = []
        }
        let collector = Collector()
        let listener = MicListener(
            sampleBuffer: { buffer in
                collector.samples.append(contentsOf: buffer)
            },
            level: { collector.levels.append($0) }
        )
        let tap = TapConverter(sampleRate: 16_000, tailRule: rule, log: { _ in }, listener: listener)
        // Small then larger then smaller resampled stereo chunks, plus mono pass-through.
        tap.feed(pcm(48_000, 1200, channels: 2) { ch, _ in ch == 0 ? 0.2 : -0.9 }, at: captured(0))
        tap.feed(pcm(48_000, 9600, channels: 2) { ch, _ in ch == 0 ? 0.4 : -0.9 }, at: captured(0.025))
        tap.feed(pcm(48_000, 600, channels: 4) { ch, _ in [0.4, 0.0, 0.2, 0.4][ch] }, at: captured(0.225))
        tap.feed(pcm(16_000, 400, channels: 1) { _, _ in 0.6 }, at: captured(0.2375))
        let total = tap.finish()
        XCTAssertEqual(collector.samples.count, total)
        XCTAssertEqual(Double(total), Double(1200 + 9600 + 600) / 3.0 + 400, accuracy: 2)
        XCTAssertFalse(collector.levels.isEmpty)
        XCTAssertEqual(Array(collector.samples.suffix(400)), [Float](repeating: 0.6, count: 400))
    }

    /// The real engine, never started: nothing is recorded.
    func testARealEngineIsReleasedAndAGoneDeviceFallsBack() {
        final class Lines: @unchecked Sendable { var all: [String] = [] }
        let lines = Lines()
        weak var released: SystemEngine?
        autoreleasepool {
            let engine = SystemEngine(device: 999_999) { lines.all.append($0) }
            engine.observeChanges {}
            engine.stop()
            released = engine
        }
        XCTAssertNil(released)
        XCTAssertEqual(lines.all, ["the chosen microphone is gone; using the default"])
    }
}
