import CoreAudio
import Dispatch

/// Silences the Mac's sound while Oro listens, so music or a video doesn't
/// reach the microphone. Only undoes a mute it made itself, and leaves a
/// device alone when it has no mute switch.
/// When the output changes mid-dictation (headphones unplugged), the old
/// device is unmuted and the new one muted under the same rules.
final class OutputMute: @unchecked Sendable {
    private let queue = DispatchQueue(label: "Oro.outputMute", qos: .userInitiated)
    private var muted: AudioDeviceID?
    private var active = false
    private var listener: AudioObjectPropertyListenerBlock?

    func mute() {
        queue.async { [self] in
            guard !active else { return }
            active = true
            muteCurrent()
            let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                guard let self, active else { return }
                unmuteOwned()
                muteCurrent()
            }
            self.listener = listener
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.outputAddress, queue, listener)
        }
    }

    func restore(completion: (@MainActor @Sendable () -> Void)? = nil) {
        queue.async { [self] in
            restoreLocked()
            if let completion {
                DispatchQueue.main.async {
                    MainActor.assumeIsolated { completion() }
                }
            }
        }
    }

    /// Blocks until mute is restored; used only during app termination.
    func restoreSync() {
        queue.sync { restoreLocked() }
    }

    private func restoreLocked() {
        guard active else { return }
        active = false
        if let listener {
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &Self.outputAddress, queue, listener)
        }
        listener = nil
        unmuteOwned()
    }

    private func muteCurrent() {
        guard let device = Self.output(), Self.isMuted(device) == false, Self.set(device, muted: true) else { return }
        muted = device
    }

    private func unmuteOwned() {
        guard let device = muted else { return }
        muted = nil
        _ = Self.set(device, muted: false)
    }

    private static var outputAddress = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                                  mScope: kAudioObjectPropertyScopeGlobal,
                                                                  mElement: kAudioObjectPropertyElementMain)

    private static func output() -> AudioDeviceID? {
        var device = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &outputAddress, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    private static var muteAddress = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyMute,
                                                                mScope: kAudioDevicePropertyScopeOutput,
                                                                mElement: kAudioObjectPropertyElementMain)

    private static func isMuted(_ device: AudioDeviceID) -> Bool? {
        var value = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectHasProperty(device, &muteAddress),
              AudioObjectGetPropertyData(device, &muteAddress, 0, nil, &size, &value) == noErr else { return nil }
        return value != 0
    }

    private static func set(_ device: AudioDeviceID, muted: Bool) -> Bool {
        var settable: DarwinBoolean = false
        guard AudioObjectIsPropertySettable(device, &muteAddress, &settable) == noErr, settable.boolValue else { return false }
        var value = UInt32(muted ? 1 : 0)
        return AudioObjectSetPropertyData(device, &muteAddress, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}
