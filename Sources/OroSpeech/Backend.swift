import FluidAudio

/// `text` with the user's words heard in `audio`.
typealias Spotter = @Sendable (_ text: String, _ timings: [TokenTiming], _ audio: [Float], Speech.Mark) async -> String

/// A handle to an active streaming recognition session.
/// `push` and `cancel` are non-blocking and safe to call from any thread.
public struct StreamSession: Sendable {
    public let id: UInt64
    private let _push: @Sendable ([Float]) -> Void
    private let _flush: @Sendable () async -> Void
    private let _finish: @Sendable (Speech.Mark) async throws -> String
    private let _cancel: @Sendable () -> Void

    public init(
        id: UInt64,
        push: @escaping @Sendable ([Float]) -> Void,
        flush: @escaping @Sendable () async -> Void = {},
        finish: @escaping @Sendable (Speech.Mark) async throws -> String,
        cancel: @escaping @Sendable () -> Void
    ) {
        self.id = id
        self._push = push
        self._flush = flush
        self._finish = finish
        self._cancel = cancel
    }

    public func push(_ samples: [Float]) {
        guard !samples.isEmpty else { return }
        _push(samples)
    }

    public func push(_ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        _push(Array(samples))
    }

    /// Waits for all previously enqueued audio chunks to be processed.
    public func flush() async {
        await _flush()
    }

    public func finish(mark: @escaping Speech.Mark = { _, _ in }) async throws -> String {
        try await _finish(mark)
    }

    public func cancel() {
        _cancel()
    }
}

struct StreamingBackend: Sendable {
    let start: @Sendable (_ id: UInt64, _ language: String, _ terms: [String]) async throws -> Void
    let push: @Sendable (_ id: UInt64, _ samples: [Float]) -> Void
    let flush: @Sendable () async -> Void
    let finish: @Sendable (_ id: UInt64, _ endSilence: Int, Speech.Mark) async throws -> String
    let cancel: @Sendable (_ id: UInt64) -> Void
}

/// A loaded speech model, as `Speech` uses it.
struct Backend: Sendable {
    /// Whether it takes the word spotter; no helper model is loaded for one that doesn't.
    let spots: Bool
    let stream: StreamingBackend?
    let write: @Sendable (_ audio: [Float], [SpokenLanguage], Spotter?, [String], Speech.Mark) async throws -> String
    let warmUp: @Sendable (_ silence: [Float]) async throws -> Void

    init(
        spots: Bool,
        stream: StreamingBackend? = nil,
        write: @escaping @Sendable (_ audio: [Float], [SpokenLanguage], Spotter?, [String], Speech.Mark) async throws -> String,
        warmUp: @escaping @Sendable (_ silence: [Float]) async throws -> Void
    ) {
        self.spots = spots
        self.stream = stream
        self.write = write
        self.warmUp = warmUp
    }

    static func parakeet(_ manager: AsrManager, usesLanguageHint: Bool) -> Backend {
        Backend(spots: true) { audio, languages, spotter, _, mark in
            let language = usesLanguageHint ? languageHint(languages)?.value : nil
            var state = try TdtDecoderState()
            let result: ASRResult
            do {
                mark(.model, true)
                defer { mark(.model, false) }
                result = try await manager.transcribe(audio, decoderState: &state, language: language)
            }
            guard let spotter, let timings = result.tokenTimings else { return result.text }
            return await spotter(result.text, timings, audio, mark)
        } warmUp: { silence in
            var state = try TdtDecoderState()
            _ = try? await manager.transcribe(silence, decoderState: &state)
        }
    }

    static func cohere(_ pipeline: CoherePipeline, _ models: CoherePipeline.LoadedModels) -> Backend {
        Backend(spots: false) { audio, languages, _, _, mark in
            let language = SpeechModel.cohereLanguage(from: languages)
            mark(.model, true)
            defer { mark(.model, false) }
            return try await pipeline.transcribeLong(
                audio: audio, models: models, language: language, transcriptMode: .clean).text
        } warmUp: { silence in
            _ = try? await pipeline.transcribe(audio: silence, models: models, language: .english, transcriptMode: .clean)
        }
    }

    static func tinyAsr(_ engine: TinyASREngine) -> Backend {
        Backend(
            spots: false,
            stream: StreamingBackend(
                start: { id, _, terms in
                    try await engine.startSession(
                        id: id,
                        language: "en",
                        beam: 0,
                        context: TinyASRContext.from(terms: terms)
                    )
                },
                push: { id, samples in
                    engine.pushSessionAudio(id: id, samples)
                },
                flush: {
                    await engine.flushQueue()
                },
                finish: { id, endSilence, mark in
                    mark(.model, true)
                    defer { mark(.model, false) }
                    return try await engine.finishSession(id: id, endSilenceSamples: endSilence)
                },
                cancel: { id in
                    engine.cancelSession(id: id)
                }
            )
        ) { audio, _, _, terms, mark in
            mark(.model, true)
            defer { mark(.model, false) }
            return try await engine.transcribe(
                audio,
                language: "en",
                beam: 0,
                retryGreedyOnEmpty: true,
                context: TinyASRContext.from(terms: terms)
            )
        } warmUp: { silence in
            guard !silence.isEmpty else { return }
            _ = try? await engine.transcribe(silence, language: "en", beam: 1, retryGreedyOnEmpty: false)
        }
    }
}
