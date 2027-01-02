import CTinyASR
import CryptoKit
import Foundation
import OroCore

/// Errors thrown when TinyASR resources are missing, downloads fail, or the C engine fails.
public enum TinyASRError: LocalizedError, Equatable, Sendable {
    case missingResources(searched: [String], missingFiles: [String])
    case environmentOverrideActive(String)
    case downloadFailed(file: String, reason: String)
    case invalidChecksum(file: String, expected: String, actual: String)
    case decompressionFailed(file: String, reason: String)
    case loadFailed(String)
    case sessionFailed(String)

    public var errorDescription: String? {
        switch self {
        case .missingResources(let searched, let missingFiles):
            let missing = missingFiles.joined(separator: ", ")
            let whereText = searched.isEmpty ? "no directories configured" : searched.joined(separator: ", ")
            return "TinyASR files missing (\(missing)). Searched: \(whereText)."
        case .environmentOverrideActive(let directory):
            return "Cannot download TinyASR while \(TinyASR.environmentKey) is set to \(directory)."
        case .downloadFailed(let file, let reason):
            return "Could not download \(file): \(reason)"
        case .invalidChecksum(let file, let expected, let actual):
            return "Checksum mismatch for \(file): expected \(expected), got \(actual)."
        case .decompressionFailed(let file, let reason):
            return "Could not decompress \(file): \(reason)"
        case .loadFailed(let reason):
            return "Could not load TinyASR: \(reason)"
        case .sessionFailed(let reason):
            return "TinyASR transcription failed: \(reason)"
        }
    }
}

/// Locates, downloads, verifies, and validates TinyASR model files.
public enum TinyASR {
    public static let modelFile = "en-es-it-pt.tzf"
    public static let vadFile = "silero_vad.onnx"
    public static let bundleSubdirectory = "tinyasr"
    public static let cacheSubdirectory = "Oro/tinyasr"
    public static let environmentKey = "ORO_TINYASR_DIR"
    public static let pinnedCommit = "c2e03f26442ab2e4b9e14c3919a85eede2f86d84"
    public static let baseURL = URL(string: "https://raw.githubusercontent.com/dkaraush/tinyasr/\(pinnedCommit)/models/")!
    /// Leading silence prepended before each utterance to avoid truncating immediate starts.
    public static let leadSilenceSamples = 9_600
    public static let defaultThreads: UInt32 = 4

    struct Asset: Equatable, Sendable {
        let name: String
        let compressedName: String
        let compressedSize: Int64
        let compressedSHA256: String
        let extractedSHA256: String
        let url: URL
    }

    static let defaultAssets: [Asset] = [
        Asset(
            name: modelFile,
            compressedName: "\(modelFile).gz",
            compressedSize: 32_201_841,
            compressedSHA256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20",
            extractedSHA256: "93d31b5893148bc52012611ad0075fd84d1b51eee5b32bac8fca39fa1c8afdf3",
            url: baseURL.appendingPathComponent("\(modelFile).gz")
        ),
        Asset(
            name: vadFile,
            compressedName: "\(vadFile).gz",
            compressedSize: 1_936_861,
            compressedSHA256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13",
            extractedSHA256: "f6f4407b41e05e277e7f5cfd9b9ae957b1dfe763c6076a934734c0b448e09b31",
            url: baseURL.appendingPathComponent("\(vadFile).gz")
        ),
    ]

    public struct Files: Equatable, Sendable {
        public let directory: URL
        public let model: URL
        public let vad: URL
    }

    public static func defaultCacheDirectory() -> URL? {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent(cacheSubdirectory, isDirectory: true)
    }

    public static func defaultBundleDirectory(bundleResources: URL? = Bundle.main.resourceURL) -> URL? {
        bundleResources?.appendingPathComponent(bundleSubdirectory, isDirectory: true)
    }

    /// Resolves `en-es-it-pt.tzf` and `silero_vad.onnx`:
    /// 1. explicit `override` directory
    /// 2. `ORO_TINYASR_DIR` environment variable
    /// 3. `cacheDirectory` (`Application Support/Oro/tinyasr/` by default)
    /// 4. `Bundle.main` `Contents/Resources/tinyasr/`
    public static func resolve(
        override: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cacheDirectory: URL? = defaultCacheDirectory(),
        bundleResources: URL? = Bundle.main.resourceURL
    ) throws -> Files {
        let candidates = candidateDirectories(
            override: override,
            environment: environment,
            cacheDirectory: cacheDirectory,
            bundleResources: bundleResources
        )
        guard !candidates.isEmpty else {
            throw TinyASRError.missingResources(searched: [], missingFiles: [modelFile, vadFile])
        }
        var perDirMissing: [(path: String, missing: [String])] = []
        var uniqueMissing: [String] = []
        for dir in candidates {
            let model = dir.appendingPathComponent(modelFile)
            let vad = dir.appendingPathComponent(vadFile)
            let missing = missingFiles(model: model, vad: vad)
            if missing.isEmpty {
                return Files(directory: dir, model: model, vad: vad)
            }
            perDirMissing.append((path: dir.path, missing: missing))
            for file in missing where !uniqueMissing.contains(file) {
                uniqueMissing.append(file)
            }
        }
        let searched = perDirMissing.count > 1
            ? perDirMissing.map { "\($0.path) (missing: \($0.missing.joined(separator: ", ")))" }
            : perDirMissing.map(\.path)
        throw TinyASRError.missingResources(searched: searched, missingFiles: uniqueMissing)
    }

    public static func isAvailable(
        override: URL? = nil,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        cacheDirectory: URL? = defaultCacheDirectory(),
        bundleResources: URL? = Bundle.main.resourceURL
    ) -> Bool {
        (try? resolve(
            override: override,
            environment: environment,
            cacheDirectory: cacheDirectory,
            bundleResources: bundleResources
        )) != nil
    }

    static func candidateDirectories(
        override: URL?,
        environment: [String: String],
        cacheDirectory: URL? = defaultCacheDirectory(),
        bundleResources: URL?
    ) -> [URL] {
        // Explicit override or env var takes precedence and does not silently fall through.
        if let override { return [override] }
        if let envPath = environment[environmentKey], !envPath.isEmpty {
            return [URL(fileURLWithPath: envPath, isDirectory: true)]
        }
        var candidates: [URL] = []
        if let cacheDirectory { candidates.append(cacheDirectory) }
        if let bundled = defaultBundleDirectory(bundleResources: bundleResources) {
            candidates.append(bundled)
        }
        return candidates
    }

    /// Verifies extracted SHA-256 checksums for all TinyASR files in `directory`.
    public static func verifyFiles(in directory: URL) -> Bool {
        verifyFiles(in: directory, assets: defaultAssets)
    }

    static func verifyFiles(in directory: URL, assets: [Asset]) -> Bool {
        assets.allSatisfy { fileMatchesChecksum(fileURL: directory.appendingPathComponent($0.name), expected: $0.extractedSHA256) }
    }

    /// Removes any TinyASR file in `directory` that fails its extracted SHA-256 check.
    /// Returns `true` if at least one file was missing or corrupt (and removed).
    public static func repairCorruptFiles(in directory: URL) -> Bool {
        repairCorruptFiles(in: directory, assets: defaultAssets)
    }

    static func repairCorruptFiles(in directory: URL, assets: [Asset]) -> Bool {
        let fm = FileManager.default
        var foundProblem = false
        for asset in assets {
            let target = directory.appendingPathComponent(asset.name)
            guard fm.fileExists(atPath: target.path) else {
                foundProblem = true
                continue
            }
            if !fileMatchesChecksum(fileURL: target, expected: asset.extractedSHA256) {
                try? fm.removeItem(at: target)
                foundProblem = true
            }
        }
        return foundProblem
    }

    /// Downloads missing or corrupt TinyASR weights, verifies `.gz` and extracted SHA-256 digests,
    /// decompresses via `/usr/bin/gzip -dc`, and atomically installs into `destination`.
    public static func download(
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        guard let destination = defaultCacheDirectory() else {
            throw TinyASRError.downloadFailed(file: modelFile, reason: "Could not locate Application Support directory.")
        }
        try await download(
            to: destination,
            session: .shared,
            environment: ProcessInfo.processInfo.environment,
            assets: defaultAssets,
            progress: progress
        )
    }

    static func download(
        to destination: URL,
        session: URLSession,
        environment: [String: String] = ProcessInfo.processInfo.environment,
        assets: [Asset] = defaultAssets,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws {
        if let envPath = environment[environmentKey], !envPath.isEmpty {
            throw TinyASRError.environmentOverrideActive(envPath)
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)

        let stagingRoot = destination.deletingLastPathComponent()
        try fm.createDirectory(at: stagingRoot, withIntermediateDirectories: true)
        let stagingDir = stagingRoot.appendingPathComponent("tinyasr-staging-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: stagingDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: stagingDir) }

        let totalBytes = Double(max(1, assets.reduce(Int64(0)) { $0 + $1.compressedSize }))
        var completedBytes: Double = 0

        for asset in assets {
            let target = destination.appendingPathComponent(asset.name)
            let assetWeight = Double(max(1, asset.compressedSize))

            if fileMatchesChecksum(fileURL: target, expected: asset.extractedSHA256) {
                completedBytes += assetWeight
                progress?(min(1, completedBytes / totalBytes))
                continue
            }

            let baseBytes = completedBytes
            let tempDownload = try await downloadFile(
                from: asset.url,
                fileName: asset.compressedName,
                session: session
            ) { fraction in
                let clamped = min(1, max(0, fraction))
                progress?(min(1, (baseBytes + clamped * assetWeight) / totalBytes))
            }

            let stagedGz = stagingDir.appendingPathComponent(asset.compressedName)
            try? fm.removeItem(at: stagedGz)
            do {
                try fm.moveItem(at: tempDownload, to: stagedGz)
            } catch {
                try? fm.removeItem(at: tempDownload)
                throw TinyASRError.downloadFailed(file: asset.compressedName, reason: error.localizedDescription)
            }

            let gzDigest = try sha256Hex(of: stagedGz)
            let expectedGz = asset.compressedSHA256.lowercased()
            guard gzDigest == expectedGz else {
                throw TinyASRError.invalidChecksum(file: asset.compressedName, expected: expectedGz, actual: gzDigest)
            }

            let stagedExtracted = stagingDir.appendingPathComponent("\(asset.name).tmp")
            try? fm.removeItem(at: stagedExtracted)
            try await decompressGzip(from: stagedGz, to: stagedExtracted, fileName: asset.compressedName)
            try? fm.removeItem(at: stagedGz)

            let extractedDigest = try sha256Hex(of: stagedExtracted)
            let expectedExtracted = asset.extractedSHA256.lowercased()
            guard extractedDigest == expectedExtracted else {
                throw TinyASRError.invalidChecksum(file: asset.name, expected: expectedExtracted, actual: extractedDigest)
            }

            try installFile(from: stagedExtracted, to: target)

            completedBytes += assetWeight
            progress?(min(1, completedBytes / totalBytes))
        }

        progress?(1)
    }

    private static func downloadFile(
        from url: URL,
        fileName: String,
        session: URLSession,
        onProgress: @escaping @Sendable (Double) -> Void
    ) async throws -> URL {
        let state = DownloadTaskBox()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let task = session.downloadTask(with: url) { location, response, error in
                    state.invalidateObservation()

                    if let error {
                        continuation.resume(throwing: TinyASRError.downloadFailed(file: fileName, reason: error.localizedDescription))
                        return
                    }
                    if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                        continuation.resume(throwing: TinyASRError.downloadFailed(file: fileName, reason: "HTTP \(http.statusCode)"))
                        return
                    }
                    guard let location else {
                        continuation.resume(throwing: TinyASRError.downloadFailed(file: fileName, reason: "No file received."))
                        return
                    }
                    // Move out of URLSession's ephemeral callback file before returning.
                    let preserved = FileManager.default.temporaryDirectory
                        .appendingPathComponent("oro-dl-\(UUID().uuidString)-\(fileName)")
                    do {
                        try FileManager.default.moveItem(at: location, to: preserved)
                        continuation.resume(returning: preserved)
                    } catch {
                        continuation.resume(throwing: TinyASRError.downloadFailed(file: fileName, reason: error.localizedDescription))
                    }
                }
                let observation = task.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
                    onProgress(progress.fractionCompleted)
                }
                state.set(task: task, observation: observation)
                task.resume()
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static func decompressGzip(from source: URL, to destination: URL, fileName: String) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            DispatchQueue.global(qos: .userInitiated).async {
                let fm = FileManager.default
                fm.createFile(atPath: destination.path, contents: nil)
                guard let outputHandle = try? FileHandle(forWritingTo: destination) else {
                    continuation.resume(throwing: TinyASRError.decompressionFailed(file: fileName, reason: "Could not open output file."))
                    return
                }
                let stderrPipe = Pipe()
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
                process.arguments = ["-dc", source.path]
                process.standardOutput = outputHandle
                process.standardError = stderrPipe
                do {
                    try process.run()
                    process.waitUntilExit()
                    try? outputHandle.close()
                    let errData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
                    guard process.terminationStatus == 0 else {
                        let stderrText = String(decoding: errData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                        let reason = stderrText.isEmpty ? "gzip exited with status \(process.terminationStatus)" : stderrText
                        continuation.resume(throwing: TinyASRError.decompressionFailed(file: fileName, reason: reason))
                        return
                    }
                    continuation.resume()
                } catch {
                    try? outputHandle.close()
                    continuation.resume(throwing: TinyASRError.decompressionFailed(file: fileName, reason: error.localizedDescription))
                }
            }
        }
    }

    private static func installFile(from source: URL, to target: URL) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: target.path) {
            _ = try fm.replaceItemAt(target, withItemAt: source)
        } else {
            try fm.moveItem(at: source, to: target)
        }
    }

    static func sha256Hex(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1_048_576), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func fileMatchesChecksum(fileURL: URL, expected: String) -> Bool {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return false }
        return (try? sha256Hex(of: fileURL)) == expected.lowercased()
    }

    private static func missingFiles(model: URL, vad: URL) -> [String] {
        let fm = FileManager.default
        var missing: [String] = []
        if !fm.fileExists(atPath: model.path) { missing.append(modelFile) }
        if !fm.fileExists(atPath: vad.path) { missing.append(vadFile) }
        return missing
    }
}

private final class DownloadTaskBox: @unchecked Sendable {
    private let lock = NSLock()
    private var task: URLSessionDownloadTask?
    private var observation: NSKeyValueObservation?
    private var cancelled = false

    func set(task: URLSessionDownloadTask, observation: NSKeyValueObservation) {
        lock.lock()
        self.task = task
        self.observation = observation
        let shouldCancel = cancelled
        lock.unlock()
        if shouldCancel {
            invalidateObservation()
            task.cancel()
        }
    }

    func invalidateObservation() {
        lock.lock()
        let current = observation
        observation = nil
        lock.unlock()
        current?.invalidate()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let currentTask = task
        let currentObservation = observation
        observation = nil
        lock.unlock()
        currentObservation?.invalidate()
        currentTask?.cancel()
    }
}

/// Optional context biasing hints passed to `tinyasr_file_set_context`.
struct TinyASRContext: Sendable, Equatable {
    var description: String?
    var score: Float = 0

    static func from(terms: [String]) -> TinyASRContext? {
        let cleaned = terms
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !cleaned.isEmpty else { return nil }
        return TinyASRContext(description: cleaned.joined(separator: ", "))
    }

    var isEmpty: Bool {
        description?.isEmpty ?? true
    }
}

private struct TinyASRWord: Decodable, Equatable {
    let text: String
    let join: Bool?
}

private struct TinyASRModelHandle: @unchecked Sendable {
    let pointer: OpaquePointer
}

/// Owns a loaded `tinyasr_models` handle and serializes all C FFI calls off Swift's cooperative pool.
final class TinyASREngine: @unchecked Sendable {
    private struct StreamingState {
        let pointer: OpaquePointer
        var jsonChunks: [String] = []
        var pending: [Float] = []
        var sanitizeScratch: [Float] = []
        /// Avoids draining `tinyasr_file_next` before real speech arrives:
        /// `libtinyasr` v10 can drop the opening clause if polled on leading silence.
        var sawSpeech = false
    }

    static let speechThreshold: Float = 0.005
    static let speechFrameSamples = 320

    private let model: OpaquePointer
    private let queue: DispatchQueue
    private let leadSilence: [Float]
    private let chunkSamples: Int
    private var sanitizeScratch: [Float] = []
    private var sessions: [UInt64: StreamingState] = [:]

    private init(model: OpaquePointer, queue: DispatchQueue, leadSilenceSamples: Int) {
        self.model = model
        self.queue = queue
        self.leadSilence = leadSilenceSamples > 0 ? [Float](repeating: 0, count: leadSilenceSamples) : []
        let chunkMs = Int(tinyasr_chunk_ms(model))
        self.chunkSamples = chunkMs > 0 ? chunkMs * 16 : 5_120
    }

    /// Loads model weights and configures threads on the dedicated serial queue off Swift's cooperative pool.
    static func load(
        modelURL: URL,
        vadURL: URL,
        threads: UInt32 = TinyASR.defaultThreads,
        queueLabel: String = "OroSpeech.tinyAsr",
        leadSilenceSamples: Int = TinyASR.leadSilenceSamples
    ) async throws -> TinyASREngine {
        let queue = DispatchQueue(label: queueLabel, qos: .userInteractive)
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
        for state in sessions.values {
            tinyasr_file_free(state.pointer)
        }
        sessions.removeAll()
        tinyasr_free(model)
    }

    /// Starts an incremental multi-threaded `tinyasr_file` streaming session on the serial queue.
    /// Uses `tinyasr_file_*` instead of `tinyasr_session_*` because `tinyasr_session_*` runs its
    /// re-decode single-threaded (6x slower post-release on M-series) and regresses WER, while
    /// `tinyasr_file_push` incrementally decodes ready windows across the thread pool with identical WER.
    func startSession(
        id: UInt64,
        language: String = "en",
        beam: UInt32 = 0,
        context: TinyASRContext? = nil
    ) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async { [self] in
                guard !language.isEmpty else {
                    continuation.resume(throwing: TinyASREngine.emptyLanguageError())
                    return
                }
                if let existing = sessions.removeValue(forKey: id) {
                    tinyasr_file_free(existing.pointer)
                }
                var errorBuffer = [CChar](repeating: 0, count: 512)
                let file = language.withCString { langPtr in
                    tinyasr_file_new(model, langPtr, beam, &errorBuffer, errorBuffer.count)
                }
                guard let file else {
                    let reason = Self.string(from: errorBuffer)
                    continuation.resume(throwing: TinyASRError.sessionFailed(reason.isEmpty ? "could not start streaming session" : reason))
                    return
                }
                if let context {
                    Self.applyContext(context, to: file)
                }
                if !leadSilence.isEmpty {
                    leadSilence.withUnsafeBufferPointer { buffer in
                        guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
                        tinyasr_file_push(file, base, buffer.count)
                    }
                }
                sessions[id] = StreamingState(pointer: file)
                continuation.resume()
            }
        }
    }

    /// Enqueues a chunk of 16 kHz mono PCM samples onto the serial queue for an active streaming session.
    /// Buffers incoming samples into exact `tinyasr_chunk_ms` (320 ms / 5120-sample) frames before calling
    /// `tinyasr_file_next`, preserving byte-for-byte parity with batch `tinyasr_file` decoding.
    func pushSessionAudio(id: UInt64, _ samples: [Float]) {
        guard !samples.isEmpty else { return }
        queue.async { [self] in
            guard var state = sessions[id] else { return }
            let inspection = Self.inspectAudio(samples)
            if inspection.needsSanitize {
                Self.sanitize(samples, into: &state.sanitizeScratch)
                state.pending.append(contentsOf: state.sanitizeScratch)
            } else {
                state.pending.append(contentsOf: samples)
            }
            var offset = 0
            while state.pending.count - offset >= chunkSamples {
                let end = offset + chunkSamples
                if !state.sawSpeech {
                    state.sawSpeech = Self.containsSpeech(state.pending[offset..<end])
                }
                state.pending[offset..<end].withUnsafeBufferPointer { buffer in
                    guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
                    tinyasr_file_push(state.pointer, base, buffer.count)
                }
                if state.sawSpeech {
                    Self.drain(state.pointer, into: &state.jsonChunks)
                }
                offset = end
            }
            if offset > 0 {
                state.pending.removeFirst(offset)
            }
            sessions[id] = state
        }
    }

    /// Copies the buffer synchronously and enqueues it onto the serial queue for an active streaming session.
    func pushSessionAudio(id: UInt64, _ samples: UnsafeBufferPointer<Float>) {
        guard !samples.isEmpty else { return }
        pushSessionAudio(id: id, Array(samples))
    }

    /// Finishes an active streaming session, frees its C handle, and returns the joined transcript.
    func finishSession(id: UInt64, endSilenceSamples: Int = 0) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard var state = sessions.removeValue(forKey: id) else {
                    continuation.resume(throwing: TinyASRError.sessionFailed("streaming session not found"))
                    return
                }
                defer { tinyasr_file_free(state.pointer) }

                if !state.pending.isEmpty {
                    state.pending.withUnsafeBufferPointer { buffer in
                        guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
                        tinyasr_file_push(state.pointer, base, buffer.count)
                    }
                    state.pending.removeAll(keepingCapacity: false)
                }

                if endSilenceSamples > 0 {
                    let silence = [Float](repeating: 0, count: endSilenceSamples)
                    silence.withUnsafeBufferPointer { buffer in
                        guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
                        tinyasr_file_push(state.pointer, base, buffer.count)
                    }
                    Self.drain(state.pointer, into: &state.jsonChunks)
                }

                tinyasr_file_finish(state.pointer)
                Self.drain(state.pointer, into: &state.jsonChunks)
                do {
                    continuation.resume(returning: try Self.joinWords(from: state.jsonChunks))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Waits until all previously enqueued session work on the serial queue has completed.
    func flushQueue() async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            queue.async { continuation.resume() }
        }
    }

    /// Frees any active streaming session for `id` so cancelled or abandoned takes never leak.
    func cancelSession(id: UInt64) {
        queue.async { [self] in
            if let existing = sessions.removeValue(forKey: id) {
                tinyasr_file_free(existing.pointer)
            }
        }
    }

    private static func emptyLanguageError() -> TinyASRError {
        .sessionFailed("language code must not be empty")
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
        let inspection = Self.inspectAudio(audio)
        if inspection.needsSanitize {
            Self.sanitize(audio, into: &sanitizeScratch)
            let primary = try decode(sanitizeScratch, language: language, beam: beam, context: context)
            if primary.isEmpty && retryGreedyOnEmpty && inspection.hasSignal && beam != 1 {
                return try decode(sanitizeScratch, language: language, beam: 1, context: context)
            }
            return primary
        }
        let primary = try decode(audio, language: language, beam: beam, context: context)
        if primary.isEmpty && retryGreedyOnEmpty && inspection.hasSignal && beam != 1 {
            return try decode(audio, language: language, beam: 1, context: context)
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
        if !leadSilence.isEmpty {
            leadSilence.withUnsafeBufferPointer { buffer in
                guard let base = buffer.baseAddress, !buffer.isEmpty else { return }
                tinyasr_file_push(file, base, buffer.count)
            }
        }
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
        withOptionalCString(context.description) { descriptionPtr in
            tinyasr_file_set_context(file, nil, descriptionPtr, nil, score)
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

    /// Matches `OroCore.trimSilence`: returns `true` if any 20 ms frame (320 samples @ 16 kHz)
    /// has RMS energy above `threshold`, ignoring isolated clicks and low-level noise.
    static func containsSpeech(
        _ samples: ArraySlice<Float>,
        frameSize: Int = speechFrameSamples,
        threshold: Float = speechThreshold
    ) -> Bool {
        guard frameSize > 0, samples.count >= frameSize else { return false }
        let limit = samples.endIndex - frameSize
        var offset = samples.startIndex
        while offset <= limit {
            if OroCore.rms(samples[offset..<(offset + frameSize)]) > threshold {
                return true
            }
            offset += frameSize
        }
        return false
    }

    static func inspectAudio(_ audio: [Float]) -> (hasSignal: Bool, needsSanitize: Bool) {
        var hasSignal = false
        var needsSanitize = false
        for sample in audio {
            if !sample.isFinite {
                needsSanitize = true
            } else {
                if sample < -1 || sample > 1 { needsSanitize = true }
                if !hasSignal && abs(sample) > 1e-5 { hasSignal = true }
            }
            if hasSignal && needsSanitize { break }
        }
        return (hasSignal, needsSanitize)
    }

    static func sanitize(_ audio: [Float], into scratch: inout [Float]) {
        scratch.removeAll(keepingCapacity: true)
        scratch.reserveCapacity(audio.count)
        for sample in audio {
            scratch.append(sample.isFinite ? min(1, max(-1, sample)) : 0)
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
