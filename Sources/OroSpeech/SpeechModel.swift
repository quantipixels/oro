import FluidAudio
import Foundation

public enum SpeechModel: String, CaseIterable, Identifiable, Sendable {
    case v3, v2
    case cohere2Nano = "cohere-2-nano"

    public var id: String { rawValue }
    var version: AsrModelVersion { self == .v2 ? .v2 : .v3 }
    public var isCohere: Bool { self == .cohere2Nano }
    public var supportsLanguages: Bool { self == .v3 || self == .cohere2Nano }
    public var supportsWordSpotter: Bool { !isCohere }
    public var title: String { "\(name) · \(detail)" }

    public var name: String {
        switch self {
        case .v3: return "Parakeet v3"
        case .v2: return "Parakeet v2"
        case .cohere2Nano: return "Cohere Transcribe 2.0 Nano"
        }
    }

    public var detail: String {
        switch self {
        case .v3: return "25 languages · 461 MB"
        case .v2: return "English only, a little more accurate · 443 MB"
        case .cohere2Nano: return "14 languages, drops fillers · 435 MB"
        }
    }

    var cacheDirectory: URL {
        switch self {
        case .v3, .v2:
            return AsrModels.defaultCacheDirectory(for: version)
        case .cohere2Nano:
            return MLModelConfigurationUtils.defaultModelsDirectory(for: CohereAsrConfig.Model.transcribe2Nano.repo)
        }
    }

    public var isDownloaded: Bool {
        switch self {
        case .v3, .v2:
            return AsrModels.modelsExist(at: cacheDirectory, version: version)
        case .cohere2Nano:
            return Self.cohereModelsExist(in: cacheDirectory)
        }
    }

    /// The set a download fetches now, or the one Oro fetched before FluidAudio 0.18.8,
    /// which the library still loads.
    static func cohereModelsExist(in directory: URL) -> Bool {
        typealias Names = ModelNames.CohereTranscribe
        let exists = { FileManager.default.fileExists(atPath: directory.appendingPathComponent($0).path) }
        // The library prefers the INT8 decoder wherever it finds it, and that one needs the K/V model.
        if exists(Names.decoderCacheExternalV5Int8CompiledFile), !exists(Names.crossKVCompiledFile) { return false }
        let current = Names.requiredModelsNanoWithWordTimestamps
            .subtracting([Names.alignmentHeadCompiledFile, Names.alignmentTokenizer])
        return current.allSatisfy(exists) || Names.requiredModels.allSatisfy(exists)
    }

    /// Maps Oro's chosen languages to a single Cohere language, or `nil` for auto-detection.
    static func cohereLanguage(from languages: [SpokenLanguage]) -> CohereAsrConfig.Language? {
        guard languages.count == 1, let only = languages.first else { return nil }
        return CohereAsrConfig.Language(rawValue: only.rawValue)
    }

    static let cohereSupportedLanguages: [SpokenLanguage] = SpokenLanguage.all
        .filter { CohereAsrConfig.Language(rawValue: $0.rawValue) != nil }
        .sorted { $0.name < $1.name }

    public var selectableLanguages: [SpokenLanguage] {
        isCohere ? Self.cohereSupportedLanguages : SpokenLanguage.all.sorted { $0.name < $1.name }
    }

    /// Languages that apply to this model (for menu title and selection state).
    public func activeLanguages(from languages: [SpokenLanguage]) -> [SpokenLanguage] {
        guard isCohere else { return languages }
        guard languages.count == 1, let only = languages.first,
              CohereAsrConfig.Language(rawValue: only.rawValue) != nil else { return [] }
        return [only]
    }

    /// `progress` hears how much is done, from 0 to 1.
    public func download(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        let progressHandler = progress.map { report -> ProgressHandler in { report($0.fractionCompleted) } }
        switch self {
        case .v3, .v2:
            _ = try await AsrModels.download(version: version, progressHandler: progressHandler)
        case .cohere2Nano:
            try await ModelHub.download(
                CohereAsrConfig.Model.transcribe2Nano.repo,
                to: MLModelConfigurationUtils.defaultModelsDirectory(),
                variant: "base",
                progressHandler: progress.map { report -> ProgressHandler in
                    // ModelHub.download reserves 0.5..1.0 for compilation, which loadModels does later.
                    { report(min(1, $0.fractionCompleted * 2)) }
                }
            )
        }
    }

    func loadBackend() async throws -> Backend {
        switch self {
        case .v3, .v2:
            let manager = AsrManager(config: .default)
            try await manager.loadModels(try await AsrModels.loadFromCache(version: version))
            return .parakeet(manager, usesLanguageHint: supportsLanguages)
        case .cohere2Nano:
            let dir = cacheDirectory
            let models = try await CoherePipeline.loadModels(
                encoderDir: dir, decoderDir: dir, vocabDir: dir,
                model: .transcribe2Nano, wordTimestamps: false
            )
            return .cohere(CoherePipeline(), models)
        }
    }
}
