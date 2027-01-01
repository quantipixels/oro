import CTinyASR
import Foundation

/// Errors thrown when TinyASR resources are missing or the C engine fails.
public enum TinyASRError: LocalizedError, Equatable, Sendable {
    case missingResources(searched: [String], missingFiles: [String])
    case notDownloadable
    case loadFailed(String)
    case sessionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingResources(let searched, let missingFiles):
            let missing = missingFiles.joined(separator: ", ")
            let whereText = searched.isEmpty ? "no directories configured" : searched.joined(separator: ", ")
            return "TinyASR files missing (\(missing)). Searched: \(whereText)."
        case .notDownloadable:
            return "TinyASR is built into Oro and cannot be downloaded separately."
        case .loadFailed(let reason):
            return "Could not load TinyASR: \(reason)"
        case .sessionFailed(let reason):
            return "TinyASR transcription failed: \(reason)"
        }
    }
}

/// Locates and validates bundled or overridden TinyASR model files.
public enum TinyASR {
    public static let modelFile = "en-es-it-pt.tzf"
    public static let vadFile = "silero_vad.onnx"
    public static let bundleSubdirectory = "tinyasr"
    public static let environmentKey = "ORO_TINYASR_DIR"
    /// Leading silence prepended before each utterance to avoid truncating immediate starts.
    public static let leadSilenceSamples = 9_600
    public static let defaultThreads: UInt32 = 4

    public struct Files: Equatable, Sendable {
        public let directory: URL
        public let model: URL
        public let vad: URL
    }

    public static func defaultBundleDirectory(bundleResources: URL? = Bundle.main.resourceURL) -> URL? {
        bundleResources?.appendingPathComponent(bundleSubdirectory, isDirectory: true)
    }

    /// Resolves `en-es-it-pt.tzf` and `silero_vad.onnx`:
    /// 1. explicit `override` directory
    /// 2. `ORO_TINYASR_DIR` environment variable
    /// 3. `Bundle.main` `Contents/Resources/tinyasr/`
    public static func resolve(
        override: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleResources: URL? = Bundle.main.resourceURL
    ) throws -> Files {
        let candidates = candidateDirectories(override: override, environment: environment, bundleResources: bundleResources)
        guard !candidates.isEmpty else {
            throw TinyASRError.missingResources(searched: [], missingFiles: [modelFile, vadFile])
        }
        var lastMissing = [modelFile, vadFile]
        for dir in candidates {
            let model = dir.appendingPathComponent(modelFile)
            let vad = dir.appendingPathComponent(vadFile)
            let missing = missingFiles(model: model, vad: vad)
            if missing.isEmpty {
                return Files(directory: dir, model: model, vad: vad)
            }
            lastMissing = missing
        }
        throw TinyASRError.missingResources(searched: candidates.map(\.path), missingFiles: lastMissing)
    }

    public static func isAvailable(
        override: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        bundleResources: URL? = Bundle.main.resourceURL
    ) -> Bool {
        (try? resolve(override: override, environment: environment, bundleResources: bundleResources)) != nil
    }

    static func candidateDirectories(
        override: URL?,
        environment: [String: String],
        bundleResources: URL?
    ) -> [URL] {
        // Explicit override or env var takes precedence and does not silently fall through to a stale bundle.
        if let override { return [override] }
        if let envPath = environment[environmentKey], !envPath.isEmpty {
            return [URL(fileURLWithPath: envPath, isDirectory: true)]
        }
        if let bundled = defaultBundleDirectory(bundleResources: bundleResources) {
            return [bundled]
        }
        return []
    }

    private static func missingFiles(model: URL, vad: URL) -> [String] {
        let fm = FileManager.default
        var missing: [String] = []
        if !fm.fileExists(atPath: model.path) { missing.append(modelFile) }
        if !fm.fileExists(atPath: vad.path) { missing.append(vadFile) }
        return missing
    }
}

/// Optional context biasing hints passed to `tinyasr_file_set_context`.
struct TinyASRContext: Sendable, Equatable {
    var title: String?
    var description: String?
    var caption: String?
    var score: Float = 0

    static func from(terms: [String]) -> TinyASRContext? {
        let cleaned = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        return TinyASRContext(description: cleaned.joined(separator: ", "))
    }

    var isEmpty: Bool {
        (title?.isEmpty ?? true) && (description?.isEmpty ?? true) && (caption?.isEmpty ?? true)
    }
}

private struct TinyASRWord: Decodable {
    let text: String
    let join: Bool?
}

private struct TinyASRModelHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

/// Owns a loaded `tinyasr_models` handle and serializes all C FFI calls off Swift's cooperative pool.
final class TinyASREngine: @unchecked Sendable {
    private let model: OpaquePointer
    private let queue: DispatchQueue
    private let leadSilenceSamples: Int

    private init(model: OpaquePointer, queue: DispatchQueue, leadSilenceSamples: Int) {
        self.model = model
        self.queue = queue
        self.leadSilenceSamples = leadSilenceSamples
    }

    /// Loads model weights and configures threads on the dedicated serial queue off Swift's cooperative pool.
    static func load(
        modelURL: URL,
        vadURL: URL,
        threads: UInt32 = TinyASR.defaultThreads,
        queueLabel: String = "OroSpeech.tinyAsr",
        leadSilenceSamples: Int = TinyASR.leadSilenceSamples
    ) async throws -> TinyASREngine {
        let queue = DispatchQueue(label: queueLabel, qos: .userInitiated)
        let clampedLeadSilence = max(0, leadSilenceSamples)
        let handle: TinyASRModelHandle = try await withCheckedThrowingContinuation { continuation in
            queue.async {
                var errorBuffer = [CChar](repeating: 0, count: 512)
                let loaded = modelURL.path.withCString { modelPath in
                    vadURL.path.withCString { vadPath in
                        tinyasr_load_file(modelPath, vadPath, &errorBuffer, errorBuffer.count)
                    }
                }
                guard let loaded else {
                    let reason = Self.string(from: errorBuffer)
                    continuation.resume(throwing: TinyASRError.loadFailed(reason.isEmpty ? "unknown error" : reason))
                    return
                }
                tinyasr_set_threads(loaded, threads)
                continuation.resume(returning: TinyASRModelHandle(pointer: loaded))
            }
        }
        return TinyASREngine(model: handle.pointer, queue: queue, leadSilenceSamples: clampedLeadSilence)
    }

    deinit {
        tinyasr_free(model)
    }

    /// Transcribes 16 kHz mono PCM samples off Swift's cooperative thread pool.
    func transcribe(
        _ audio: [Float],
        language: String = "en",
        beam: UInt32 = 0,
        retryGreedyOnEmpty: Bool = true,
        context: TinyASRContext? = nil
    ) async throws -> String {
        guard !audio.isEmpty else { return "" }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do {
                    let text = try self.runFilePass(
                        audio,
                        language: language,
                        beam: beam,
                        retryGreedyOnEmpty: retryGreedyOnEmpty,
                        context: context
                    )
                    continuation.resume(returning: text)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runFilePass(
        _ audio: [Float],
        language: String,
        beam: UInt32,
        retryGreedyOnEmpty: Bool,
        context: TinyASRContext?
    ) throws -> String {
        guard !language.isEmpty else {
            throw TinyASRError.sessionFailed("language code must not be empty")
        }
        let sanitized = Self.prepareAudio(audio, leadSilenceSamples: leadSilenceSamples)
        let hasSignal = audio.contains { $0.isFinite && abs($0) > 1e-5 }
        let primary = try decode(sanitized, language: language, beam: beam, context: context)
        if primary.isEmpty && retryGreedyOnEmpty && hasSignal && beam != 1 {
            return try decode(sanitized, language: language, beam: 1, context: context)
        }
        return primary
    }

    private func decode(
        _ pcm: [Float],
        language: String,
        beam: UInt32,
        context: TinyASRContext?
    ) throws -> String {
        var errorBuffer = [CChar](repeating: 0, count: 512)
        let file = language.withCString { langPtr in
            tinyasr_file_new(model, langPtr, beam, &errorBuffer, errorBuffer.count)
        }
        guard let file else {
            let reason = Self.string(from: errorBuffer)
            throw TinyASRError.sessionFailed(reason.isEmpty ? "could not start transcription" : reason)
        }
        defer { tinyasr_file_free(file) }

        if let context {
            Self.applyContext(context, to: file)
        }

        var jsonChunks: [String] = []
        pcm.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
            tinyasr_file_push(file, base, buffer.count)
        }
        Self.drain(file, into: &jsonChunks)
        tinyasr_file_finish(file)
        Self.drain(file, into: &jsonChunks)

        return try Self.joinWords(from: jsonChunks)
    }

    static func sanitizedContextScore(_ score: Float) -> Float {
        score.isFinite && score > 0 ? score : 0
    }

    private static func applyContext(_ context: TinyASRContext, to file: OpaquePointer) {
        guard !context.isEmpty else { return }
        let score = sanitizedContextScore(context.score)
        withOptionalCString(context.title) { titlePtr in
            withOptionalCString(context.description) { descriptionPtr in
                withOptionalCString(context.caption) { captionPtr in
                    tinyasr_file_set_context(file, titlePtr, descriptionPtr, captionPtr, score)
                }
            }
        }
    }

    private static func withOptionalCString<R>(_ value: String?, _ body: (UnsafePointer<CChar>?) -> R) -> R {
        guard let value, !value.isEmpty else { return body(nil) }
        return value.withCString { body($0) }
    }

    /// Copies each JSON string owned by `file` before the next call overwrites or frees its buffer.
    private static func drain(_ file: OpaquePointer, into chunks: inout [String]) {
        while let raw = tinyasr_file_next(file) {
            chunks.append(String(cString: raw))
        }
    }

    static func prepareAudio(_ audio: [Float], leadSilenceSamples: Int) -> [Float] {
        let lead = max(0, leadSilenceSamples)
        var padded = [Float]()
        padded.reserveCapacity(lead + audio.count)
        padded.append(contentsOf: repeatElement(Float(0), count: lead))
        for sample in audio {
            padded.append(sample.isFinite ? min(1, max(-1, sample)) : 0)
        }
        return padded
    }

    static func joinWords(from jsonChunks: [String]) throws -> String {
        let decoder = JSONDecoder()
        var result = ""
        for chunk in jsonChunks {
            let words = try decoder.decode([TinyASRWord].self, from: Data(chunk.utf8))
            for word in words where !word.text.isEmpty {
                if !result.isEmpty && word.join != true {
                    result.append(" ")
                }
                result.append(word.text)
            }
        }
        return result.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func string(from buffer: [CChar]) -> String {
        let bytes = buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}
