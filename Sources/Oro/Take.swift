import Foundation
import OroCore
import OroSpeech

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
    private var _stream: StreamSession?
    private var _streamDisabled = false
    private var _micOpened = false

    init(id: TakeID = 0) {
        self.id = id
    }

    /// Appends resampled audio directly from the microphone tap thread,
    /// avoiding main-thread hops and reallocations on every CoreAudio buffer.
    /// When a streaming session is attached, forwards each chunk in order under the same lock
    /// so `detachStream()` never races ahead of an in-flight chunk.
    func appendSamples(_ chunk: UnsafeBufferPointer<Float>) {
        guard !chunk.isEmpty else { return }
        sampleLock.withLock {
            if _samples.isEmpty {
                _samples.reserveCapacity(max(Self.initialSampleCapacity, chunk.count))
            }
            _samples.append(contentsOf: chunk)
            _stream?.push(chunk)
        }
    }

    func appendSamples(_ chunk: [Float]) {
        chunk.withUnsafeBufferPointer { appendSamples($0) }
    }

    /// Attaches a live streaming session and feeds any samples already captured since key-down.
    /// Returns `false` if streaming was already disabled (take dropped, finishing, or microphone restarted).
    func attachStream(_ session: StreamSession) -> Bool {
        sampleLock.withLock {
            guard !_streamDisabled else { return false }
            _stream = session
            if !_samples.isEmpty {
                session.push(_samples)
            }
            return true
        }
    }

    /// Records a `MicListener.Event.opening`. Returns `true` when this is a restart mid-take
    /// (second or later opening), signaling callers to cancel streaming and fall back to batch.
    func noteMicrophoneOpening() -> Bool {
        sampleLock.withLock {
            if _micOpened {
                return true
            }
            _micOpened = true
            return false
        }
    }

    /// Atomically disables and detaches any active streaming session.
    func detachStream() -> StreamSession? {
        sampleLock.withLock {
            _streamDisabled = true
            let existing = _stream
            _stream = nil
            return existing
        }
    }

    /// Moves all accumulated samples out in O(1) and releases the buffer.
    func drainSamples() -> [Float] {
        sampleLock.withLock {
            var drained: [Float] = []
            swap(&drained, &_samples)
            return drained
        }
    }

    /// Transcribes a finished take, preferring `stream` when available and falling back to batch
    /// `trim` + `batchWrite` on stream error or empty stream text (so short utterances get greedy retry).
    static func transcribe(
        rawSamples: [Float],
        stream: StreamSession?,
        stages: Stages,
        trim: ([Float]) -> [Float],
        batchWrite: ([Float], @escaping Speech.Mark) async throws -> String,
        onError: (String) -> Void = { _ in }
    ) async -> DictationMachine.Transcript {
        guard !rawSamples.isEmpty else {
            stream?.cancel()
            return .silence
        }
        if let stream {
            do {
                let text = try await stream.finish(mark: stages.mark)
                if !text.isEmpty {
                    return .text(text)
                }
            } catch {
                onError("streaming transcription failed; falling back to batch: \(error.localizedDescription)")
                stream.cancel()
            }
        }
        let audio = stages.time(.trim) { trim(rawSamples) }
        guard !audio.isEmpty else {
            return .silence
        }
        do {
            return .text(try await batchWrite(audio, stages.mark))
        } catch {
            onError("transcription failed: \(error.localizedDescription)")
            return .failed
        }
    }
}
