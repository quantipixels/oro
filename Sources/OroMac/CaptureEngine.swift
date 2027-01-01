@preconcurrency import AVFoundation
import CoreAudio
import OroObjC

/// What a session needs from one audio engine. Tests stand in for it, with no microphone.
protocol CaptureEngine: AnyObject, Sendable {
    /// The rate the input hardware runs at.
    var hardwareSampleRate: Double { get }
    /// The format a tap would be given.
    var tapFormat: AVAudioFormat { get }
    var isRunning: Bool { get }
    /// How long before its time stamp a buffer's audio was spoken; nil when that can't be trusted.
    var inputLatency: TimeInterval? { get }
    /// The microphone being heard, which the default input may have changed. Its `id` stays the same
    /// when it is plugged in again; Core Audio's device number may not.
    var input: (id: String, name: String)? { get }
    /// `handler` is called, on any thread, when the engine's configuration changes.
    func observeChanges(_ handler: @escaping @Sendable () -> Void)
    /// Installs a tap in `tapFormat` and starts. The time is when a buffer's first sample was captured.
    func start(tap: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) throws
    /// Removes the tap, stops, and forgets the change handler.
    func stop()
}

/// An `AVAudioEngine` used for one stretch of listening and then dropped. A reused one can
/// keep the format of a device that has gone and lose every dictation after it.
final class SystemEngine: CaptureEngine, @unchecked Sendable {
    private var engine = AVAudioEngine()
    private var observer: NSObjectProtocol?
    private var tapped = false
    /// The chosen microphone; nil for the system's default input.
    private var chosen: AudioDeviceID?
    private let log: @Sendable (String) -> Void

    init(device: AudioDeviceID?, log: @escaping @Sendable (String) -> Void) {
        self.log = log
        chosen = device
        if let device, !select(device) {
            chosen = nil
            log("the chosen microphone is gone; using the default")
            engine = AVAudioEngine()  // a refused device leaves the engine with no input
        }
    }

    private func select(_ device: AudioDeviceID) -> Bool {
        guard let unit = engine.inputNode.audioUnit else { return false }
        var id = device
        guard AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0,
                                   &id, UInt32(MemoryLayout.size(ofValue: id))) == noErr else { return false }
        // The node keeps handing taps the default device's format; give it this device's.
        var stream = engine.inputNode.inputFormat(forBus: 0).streamDescription.pointee
        return AudioUnitSetProperty(unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1,
                                    &stream, UInt32(MemoryLayout.size(ofValue: stream))) == noErr
    }

    var hardwareSampleRate: Double { engine.inputNode.inputFormat(forBus: 0).sampleRate }
    var tapFormat: AVAudioFormat { engine.inputNode.outputFormat(forBus: 0) }
    var isRunning: Bool { engine.isRunning }

    /// Read from the microphone itself: the running engine's own device is a private aggregate.
    var inputLatency: TimeInterval? {
        guard let device = chosen ?? AudioHardware.systemDefault(),
              let transport: UInt32 = device.first(kAudioDevicePropertyTransportType),
              let latency: UInt32 = device.first(kAudioDevicePropertyLatency, kAudioObjectPropertyScopeInput),
              let safety: UInt32 = device.first(kAudioDevicePropertySafetyOffset, kAudioObjectPropertyScopeInput),
              let stream: UInt32 = device.first(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput),
              let streamLatency: UInt32 = stream.first(kAudioStreamPropertyLatency),
              let rate: Double = device.first(kAudioDevicePropertyNominalSampleRate) else { return nil }
        return Self.trustedLatency(transport: transport, frames: Double(latency) + Double(safety) + Double(streamLatency),
                                   rate: rate)
    }

    var input: (id: String, name: String)? {
        guard let device = chosen ?? AudioHardware.systemDefault()
        else { return nil }
        guard let id = device.text(kAudioDevicePropertyDeviceUID), let name = device.text(kAudioObjectPropertyName) else { return nil }
        return (id, name)
    }

    /// Only wired inputs are believed. A Bluetooth or other wireless or software input can report less
    /// than its true delay, and then a last word looks like silence.
    static func trustedLatency(transport: UInt32, frames: Double, rate: Double) -> TimeInterval? {
        let wired = [kAudioDeviceTransportTypeBuiltIn, kAudioDeviceTransportTypeUSB, kAudioDeviceTransportTypePCI,
                     kAudioDeviceTransportTypeThunderbolt, kAudioDeviceTransportTypeFireWire]
        let latency = frames / rate
        guard wired.contains(transport), rate > 0, latency >= 0, latency < 0.5 else { return nil }
        return latency
    }

    func observeChanges(_ handler: @escaping @Sendable () -> Void) {
        observer = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in handler() }
    }

    /// AVAudioEngine can raise an exception from each of these, which Swift cannot catch.
    func start(tap: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) throws {
        let input = engine.inputNode
        let format = tapFormat
        if let raised = OroCatchException({
            input.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, time in tap(buffer, time) }
        }) { throw raised }
        tapped = true
        var failure: Error?
        if let raised = OroCatchException({
            do { try engine.start() } catch { failure = error }
        }) { failure = raised }
        if let failure { throw failure }
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if tapped, let raised = OroCatchException({ engine.inputNode.removeTap(onBus: 0) }) {
            log("microphone removeTap raised \(raised.localizedDescription)")
        }
        tapped = false
        engine.stop()
    }
}

/// Reads of CoreAudio properties, which open nothing.
extension AudioObjectID {
    func text(_ selector: AudioObjectPropertySelector) -> String? {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var value: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout.size(ofValue: value))
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, $0)
        }
        guard status == noErr, let value else { return nil }
        return value.takeRetainedValue() as String
    }

    /// A property's values: of a list of streams, each stream.
    func all<T: Numeric>(_ selector: AudioObjectPropertySelector,
                         _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [T] {
        var address = AudioObjectPropertyAddress(mSelector: selector, mScope: scope,
                                                 mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let width = MemoryLayout<T>.stride
        guard AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size) == noErr, size >= width else { return [] }
        var values = [T](repeating: .zero, count: Int(size) / width)
        let status = values.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return [] }
        return Array(values.prefix(Int(size) / width))
    }

    func first<T: Numeric>(_ selector: AudioObjectPropertySelector,
                           _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> T? {
        (all(selector, scope) as [T]).first
    }
}
