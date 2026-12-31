import FluidAudio

/// `text` with the user's words heard in `audio`.
typealias Spotter = @Sendable (_ text: String, _ timings: [TokenTiming], _ audio: [Float], Speech.Mark) async -> String

/// A loaded speech model, as `Speech` uses it.
struct Backend: Sendable {
    /// Whether it takes the word spotter; no helper model is loaded for one that doesn't.
    let spots: Bool
    let write: @Sendable (_ audio: [Float], [SpokenLanguage], Spotter?, Speech.Mark) async throws -> String
    let warmUp: @Sendable (_ silence: [Float]) async throws -> Void

    static func parakeet(_ manager: AsrManager, usesLanguageHint: Bool) -> Backend {
        Backend(spots: true) { audio, languages, spotter, mark in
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
        Backend(spots: false) { audio, languages, _, mark in
            let language = SpeechModel.cohereLanguage(from: languages)
            mark(.model, true)
            defer { mark(.model, false) }
            return try await pipeline.transcribeLong(
                audio: audio, models: models, language: language, transcriptMode: .clean).text
        } warmUp: { silence in
            _ = try? await pipeline.transcribe(audio: silence, models: models, language: .english, transcriptMode: .clean)
        }
    }
}
