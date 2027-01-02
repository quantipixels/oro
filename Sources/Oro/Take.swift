import Foundation
import OroCore

/// One dictation, from pressing the hotkey until its text is delivered.
/// Everything a take needs travels with it, so a later take can't overwrite it.
final class Take {
    /// What `DictationMachine` calls this take.
    let id: TakeID
    /// Initial sample buffer capacity reserved on first append (~5s at 16 kHz)
    /// to avoid repeated array reallocations during typical dictations.
    static let initialSampleCapacity = 80_000

    /// The box focused when the take started; where its text goes.
    var target: Focus?
    /// Frontmost app PID pinned at keyDown; later Focus reads from any other PID are rejected.
    var targetPid: pid_t?
    /// When the hotkey was let go, for timing how long the text took.
    var released: Date?
    /// The same moment on the host clock, which the audio's capture times use.
    var releasedAt: TimeInterval?
    /// Signpost intervals for this take.
    let stages = Stages()

    private let sampleLock = NSLock()
    private var _samples: [Float] = []

    init(id: TakeID = 0) {
        self.id = id
    }

    /// Appends resampled audio directly from the microphone tap thread,
    /// avoiding main-thread hops and reallocations on every CoreAudio buffer.
    func appendSamples(_ chunk: UnsafeBufferPointer<Float>) {
        guard !chunk.isEmpty else { return }
        sampleLock.withLock {
            if _samples.isEmpty {
                _samples.reserveCapacity(max(Self.initialSampleCapacity, chunk.count))
            }
            _samples.append(contentsOf: chunk)
        }
    }

    func appendSamples(_ chunk: [Float]) {
        chunk.withUnsafeBufferPointer { appendSamples($0) }
    }

    /// Moves all accumulated samples out in O(1) and releases the buffer.
    func drainSamples() -> [Float] {
        sampleLock.withLock {
            var drained: [Float] = []
            swap(&drained, &_samples)
            return drained
        }
    }
}
