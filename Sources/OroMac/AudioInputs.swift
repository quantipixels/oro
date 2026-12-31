import CoreAudio
import Foundation

/// A connected microphone.
public struct AudioInput: Equatable, Sendable {
    public enum Kind: Sendable { case builtIn, bluetooth, display, other }
    /// Its permanent id: the same when it is plugged in again, which `device` may not be.
    public let id: String
    public let device: AudioDeviceID
    public let name: String
    public let kind: Kind

    public init(id: String, device: AudioDeviceID, name: String, kind: Kind) {
        (self.id, self.device, self.name, self.kind) = (id, device, name, kind)
    }
}

/// The microphones CoreAudio lists. Only properties are read. Tests stand in for it.
public struct AudioHardware: Sendable {
    public var inputs: @Sendable () -> [AudioInput]
    /// The device number of the system's input.
    public var defaultInput: @Sendable () -> AudioDeviceID?

    public init(inputs: @escaping @Sendable () -> [AudioInput], defaultInput: @escaping @Sendable () -> AudioDeviceID?) {
        (self.inputs, self.defaultInput) = (inputs, defaultInput)
    }

    public func device(for id: String) -> AudioDeviceID? { inputs().first { $0.id == id }?.device }

    public static let system = AudioHardware(inputs: {
        let devices: [AudioDeviceID] = AudioObjectID(kAudioObjectSystemObject).all(kAudioHardwarePropertyDevices)
        return devices.compactMap(input)
    }, defaultInput: { systemDefault() })

    static func systemDefault() -> AudioDeviceID? {
        AudioObjectID(kAudioObjectSystemObject).first(kAudioHardwarePropertyDefaultInputDevice)
    }

    /// nil for a device with nothing to hear, or one macOS would not offer as an input.
    private static func input(_ device: AudioDeviceID) -> AudioInput? {
        let scope = kAudioObjectPropertyScopeInput
        let streams: [AudioStreamID] = device.all(kAudioDevicePropertyStreams, scope)
        let hidden: UInt32? = device.first(kAudioDevicePropertyIsHidden)
        let offered: UInt32? = device.first(kAudioDevicePropertyDeviceCanBeDefaultDevice, scope)
        guard !streams.isEmpty, hidden != 1, offered != 0,
              let id = device.text(kAudioDevicePropertyDeviceUID), let name = device.text(kAudioObjectPropertyName),
              !id.hasPrefix("CADefaultDeviceAggregate") else { return nil }  // an audio engine's own
        let transport: UInt32 = device.first(kAudioDevicePropertyTransportType) ?? 0
        return AudioInput(id: id, device: device, name: name, kind: kind(transport: transport, name: name))
    }

    static func kind(transport: UInt32, name: String) -> AudioInput.Kind {
        switch transport {
        case kAudioDeviceTransportTypeBuiltIn: .builtIn
        case kAudioDeviceTransportTypeBluetooth, kAudioDeviceTransportTypeBluetoothLE: .bluetooth
        case kAudioDeviceTransportTypeHDMI, kAudioDeviceTransportTypeDisplayPort: .display
        default: name.contains("Display") ? .display : .other
        }
    }

    /// Posted on the main thread when a device comes or goes, or the system's input changes.
    public static let changed = Notification.Name("Oro.audioInputsChanged")

    /// Starts or stops posting `changed`.
    public static func listen(_ on: Bool) {
        for selector in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice] {
            var address = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                                     mElement: kAudioObjectPropertyElementMain)
            let system = AudioObjectID(kAudioObjectSystemObject)
            if on {
                AudioObjectAddPropertyListener(system, &address, devicesChanged, nil)
            } else {
                AudioObjectRemovePropertyListener(system, &address, devicesChanged, nil)
            }
        }
    }
}

/// Carries no pointer, so a call already on its way when listening stops has nothing to reach.
private let devicesChanged: AudioObjectPropertyListenerProc = { _, _, _, _ in
    DispatchQueue.main.async { NotificationCenter.default.post(name: AudioHardware.changed, object: nil) }
    return noErr
}
