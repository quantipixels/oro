import FluidAudio
import Foundation
import OroCore

extension Words {
    var vocabulary: CustomVocabularyContext {
        // A stricter likeness than FluidAudio's 0.52, which turned "file" into a listed word.
        CustomVocabularyContext(terms: terms.sorted { $0.key < $1.key }.map {
            CustomVocabularyTerm(text: $0.key, aliases: $0.value.isEmpty ? nil : $0.value)
        }, minSimilarity: 0.65)
    }
}

/// Listening for the user's words needs a second, smaller model (about 100 MB)
/// that spots them in the audio and corrects the transcript.
public enum WordSpotter {
    public static var isDownloaded: Bool { CtcModels.modelsExist(at: CtcModels.defaultCacheDirectory()) }

    public static func download() async throws { _ = try await CtcModels.download() }
}

extension Speech {
    /// The word spotter's models in `directory`, loaded once, or nil when they aren't all there.
    /// Deleting or downloading them again is noticed, so an old copy is never handed out.
    func spotterModels(at directory: URL = CtcModels.defaultCacheDirectory()) async throws -> CtcModels? {
        guard CtcModels.modelsExist(at: directory) else {
            spotterModels.drop()
            return nil
        }
        let stamp = [directory.path] + ModelNames.CTC.requiredFiles.sorted().map { name in
            let file = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(name).path)
            return "\(file?[.systemFileNumber] ?? "") \(file?[.modificationDate] ?? "")"
        }
        return try await spotterModels.value(for: stamp) { try await CtcModels.load(from: directory) }
    }

    func session(for words: Words) async throws -> VocabularyBoostingSession? {
        guard !words.terms.isEmpty, let models = try await spotterModels() else { return nil }
        // Without the acoustic rescue, a word is only replaced when it already
        // looks like one of the user's words; with it, short lists replaced
        // ordinary words ("The meeting" became "The Kubernetes" in testing).
        return try await VocabularyBoostingSession(
            vocabulary: words.vocabulary, ctcModels: models,
            config: VocabularyRescorer.Config(spotterRescueEnabled: false))
    }
}

extension VocabularyBoostingSession {
    /// `text` with the user's words heard in `audio`. The second model runs only
    /// when something in the text is close to one of them. Nothing else can change
    /// the text while the acoustic rescue is off (see `Speech.session`).
    func boost(_ text: String, timings: [TokenTiming], audio: [Float], mark: Speech.Mark) async -> String {
        guard hasCTCRescoringCandidates(text: text, tokenTimings: timings) else { return text }
        mark(.wordSpotter, true)
        defer { mark(.wordSpotter, false) }
        return await rescore(text: text, tokenTimings: timings, audioSamples: audio)?.text ?? text
    }
}

/// A language the user can say they speak; its `rawValue` is the saved code.
public struct SpokenLanguage: RawRepresentable, Hashable, Sendable {
    let value: Language

    public init?(rawValue: String) {
        guard let value = Language(rawValue: rawValue) else { return nil }
        self.value = value
    }

    public var rawValue: String { value.rawValue }
    public var name: String { Locale.current.localizedString(forLanguageCode: rawValue) ?? rawValue }

    static let all = Language.allCases.compactMap { SpokenLanguage(rawValue: $0.rawValue) }
}

/// The hint the model gets from the chosen languages. The model can only be
/// held to an alphabet, so the hint is given only when every chosen language
/// shares one; a Latin and a Cyrillic choice together get no hint.
public func languageHint(_ languages: [SpokenLanguage]) -> SpokenLanguage? {
    guard let first = languages.first, Set(languages.map(\.value.script)).count == 1 else { return nil }
    return first
}
