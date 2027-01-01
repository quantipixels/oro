import XCTest
@testable import Oro
@testable import OroSpeech

private extension SpokenLanguage {
    static let english = SpokenLanguage(rawValue: "en")!
    static let french = SpokenLanguage(rawValue: "fr")!
    static let german = SpokenLanguage(rawValue: "de")!
    static let russian = SpokenLanguage(rawValue: "ru")!
}

final class SpeechModelTests: XCTestCase {
    func testSpeechModelCapabilities() {
        XCTAssertFalse(SpeechModel.v3.isCohere)
        XCTAssertTrue(SpeechModel.v3.supportsLanguages)
        XCTAssertTrue(SpeechModel.v3.supportsWordSpotter)

        XCTAssertFalse(SpeechModel.v2.isCohere)
        XCTAssertFalse(SpeechModel.v2.supportsLanguages)
        XCTAssertTrue(SpeechModel.v2.supportsWordSpotter)

        XCTAssertTrue(SpeechModel.cohere2Nano.isCohere)
        XCTAssertFalse(SpeechModel.cohere2Nano.isTinyAsr)
        XCTAssertTrue(SpeechModel.cohere2Nano.supportsLanguages)
        XCTAssertFalse(SpeechModel.cohere2Nano.supportsWordSpotter)
        XCTAssertEqual(SpeechModel.cohere2Nano.rawValue, "cohere-2-nano")
        XCTAssertTrue(SpeechModel.cohere2Nano.name.contains("Cohere"))

        XCTAssertFalse(SpeechModel.tinyAsr.isCohere)
        XCTAssertTrue(SpeechModel.tinyAsr.isTinyAsr)
        XCTAssertFalse(SpeechModel.tinyAsr.supportsLanguages)
        XCTAssertFalse(SpeechModel.tinyAsr.supportsWordSpotter)
        XCTAssertEqual(SpeechModel.tinyAsr.rawValue, "tiny-asr")
        XCTAssertEqual(SpeechModel.tinyAsr.name, "TinyASR")
        XCTAssertEqual(SpeechModel.tinyAsr.detail, "English · 39 MB")
        XCTAssertEqual(SpeechModel.tinyAsr.title, "TinyASR · English · 39 MB")
        XCTAssertEqual(SpeechModel.tinyAsr.selectableLanguages, [])
        XCTAssertEqual(SpeechModel.tinyAsr.activeLanguages(from: [.english, .french]), [])
    }

    private func makeDefaults(_ name: String) -> (UserDefaults, String) {
        let suiteName = "oro-test-\(name)-\(UUID().uuidString)"
        UserDefaults.standard.removePersistentDomain(forName: suiteName)
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        return (defaults, suiteName)
    }

    func testFreshInstallDefaultsToTinyAsrAndPersistsWhenSaving() {
        let (defaults, _) = makeDefaults("fresh-saving")
        let settings = Settings(defaults: defaults, saving: true, v3Downloaded: { false }, historyExists: { false })
        XCTAssertEqual(settings.model, .tinyAsr)
        XCTAssertEqual(settings.hotkey, .fn)
        XCTAssertEqual(defaults.string(forKey: Config.Key.model), SpeechModel.tinyAsr.rawValue)

        // Later launch sees v3 appear on disk, but keeps the persisted fresh-install choice.
        let relaunched = Settings(defaults: defaults, saving: true, v3Downloaded: { true }, historyExists: { true })
        XCTAssertEqual(relaunched.model, .tinyAsr)
    }

    func testFreshInstallDoesNotPersistWhenSavingIsFalse() {
        let (defaults, _) = makeDefaults("fresh-nosave")
        let settings = Settings(defaults: defaults, saving: false, v3Downloaded: { false }, historyExists: { false })
        XCTAssertEqual(settings.model, .tinyAsr)
        XCTAssertNil(defaults.string(forKey: Config.Key.model))
        XCTAssertNil(defaults.data(forKey: Config.Key.hotkey))
    }

    func testExistingV3OnDiskIsPreservedAndPersisted() {
        let (defaults, _) = makeDefaults("v3-disk")
        let settings = Settings(defaults: defaults, saving: true, v3Downloaded: { true }, historyExists: { false })
        XCTAssertEqual(settings.model, .v3)
        XCTAssertEqual(defaults.string(forKey: Config.Key.model), SpeechModel.v3.rawValue)
    }

    func testPriorDictationHistoryPreservesV3AndRightOption() {
        let (defaults, _) = makeDefaults("history")
        let settings = Settings(defaults: defaults, saving: true, v3Downloaded: { false }, historyExists: { true })
        XCTAssertEqual(settings.model, .v3)
        XCTAssertEqual(settings.hotkey, .rightOption)
        XCTAssertEqual(defaults.string(forKey: Config.Key.model), SpeechModel.v3.rawValue)
    }

    func testSavedModelKeyTakesPrecedenceOverV3OnDiskAndHistory() {
        let (defaults, _) = makeDefaults("saved-model")
        defaults.set(SpeechModel.cohere2Nano.rawValue, forKey: Config.Key.model)
        var checkedDisk = false
        let settings = Settings(defaults: defaults, saving: true, v3Downloaded: { checkedDisk = true; return true }, historyExists: { true })
        XCTAssertEqual(settings.model, .cohere2Nano)
        XCTAssertFalse(checkedDisk)
    }

    func testModeKeyAloneDoesNotKeepLegacyHotkey() {
        let (defaults, _) = makeDefaults("mode-only")
        defaults.set(Mode.toggle.rawValue, forKey: Config.Key.mode)
        let settings = Settings(defaults: defaults, saving: true, v3Downloaded: { false }, historyExists: { false })
        XCTAssertEqual(settings.hotkey, .fn)
        XCTAssertEqual(settings.model, .tinyAsr)
        XCTAssertEqual(defaults.string(forKey: Config.Key.model), SpeechModel.tinyAsr.rawValue)
    }

    func testTinyAsrDownloadSuccessAndProgress() async throws {
        let root = try makeTempDir("tinyasr-success")
        let destination = root.appendingPathComponent("tinyasr", isDirectory: true)
        let fixture = try makeTinyAsrFixture(in: root)
        let session = StubURLProtocol.makeSession { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
            if let data = fixture.payloads[request.url!] {
                return (response, data)
            }
            return (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        let progressLock = NSLock()
        var reported: [Double] = []
        try await TinyASR.download(
            to: destination,
            session: session,
            environment: [:],
            assets: fixture.assets,
            progress: { value in
                progressLock.lock()
                reported.append(value)
                progressLock.unlock()
            }
        )

        XCTAssertTrue(TinyASR.verifyFiles(in: destination, assets: fixture.assets))
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(TinyASR.modelFile)), fixture.modelData)
        XCTAssertEqual(try Data(contentsOf: destination.appendingPathComponent(TinyASR.vadFile)), fixture.vadData)
        XCTAssertEqual(reported.last, 1.0)
        XCTAssertTrue(try stagingEntries(in: root).isEmpty)
    }

    func testTinyAsrDownloadFailsOnHTTP404AndCleansTempFiles() async throws {
        let root = try makeTempDir("tinyasr-404")
        let destination = root.appendingPathComponent("tinyasr", isDirectory: true)
        let fixture = try makeTinyAsrFixture(in: root)
        let session = StubURLProtocol.makeSession { request in
            (HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }

        do {
            try await TinyASR.download(to: destination, session: session, environment: [:], assets: fixture.assets)
            XCTFail("expected HTTP 404 failure")
        } catch let error as TinyASRError {
            XCTAssertEqual(error, .downloadFailed(file: "\(TinyASR.modelFile).gz", reason: "HTTP 404"))
        }
        XCTAssertTrue(try stagingEntries(in: root).isEmpty)
    }

    func testTinyAsrDownloadRejectsBadCompressedChecksum() async throws {
        let root = try makeTempDir("tinyasr-bad-gz")
        let destination = root.appendingPathComponent("tinyasr", isDirectory: true)
        let fixture = try makeTinyAsrFixture(in: root)
        let badAssets = [
            TinyASR.Asset(
                name: fixture.assets[0].name,
                compressedName: fixture.assets[0].compressedName,
                compressedSize: fixture.assets[0].compressedSize,
                compressedSHA256: String(repeating: "0", count: 64),
                extractedSHA256: fixture.assets[0].extractedSHA256,
                url: fixture.assets[0].url
            )
        ]
        let session = StubURLProtocol.makeSession { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, fixture.payloads[request.url!] ?? Data())
        }

        do {
            try await TinyASR.download(to: destination, session: session, environment: [:], assets: badAssets)
            XCTFail("expected bad compressed checksum failure")
        } catch let TinyASRError.invalidChecksum(file, expected, _) {
            XCTAssertEqual(file, "\(TinyASR.modelFile).gz")
            XCTAssertEqual(expected, String(repeating: "0", count: 64))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent(TinyASR.modelFile).path))
        XCTAssertTrue(try stagingEntries(in: root).isEmpty)
    }

    func testTinyAsrDownloadRejectsBadExtractedChecksum() async throws {
        let root = try makeTempDir("tinyasr-bad-extracted")
        let destination = root.appendingPathComponent("tinyasr", isDirectory: true)
        let fixture = try makeTinyAsrFixture(in: root)
        let badAssets = [
            TinyASR.Asset(
                name: fixture.assets[0].name,
                compressedName: fixture.assets[0].compressedName,
                compressedSize: fixture.assets[0].compressedSize,
                compressedSHA256: fixture.assets[0].compressedSHA256,
                extractedSHA256: String(repeating: "f", count: 64),
                url: fixture.assets[0].url
            )
        ]
        let session = StubURLProtocol.makeSession { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, fixture.payloads[request.url!] ?? Data())
        }

        do {
            try await TinyASR.download(to: destination, session: session, environment: [:], assets: badAssets)
            XCTFail("expected bad extracted checksum failure")
        } catch let TinyASRError.invalidChecksum(file, expected, _) {
            XCTAssertEqual(file, TinyASR.modelFile)
            XCTAssertEqual(expected, String(repeating: "f", count: 64))
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.appendingPathComponent(TinyASR.modelFile).path))
        XCTAssertTrue(try stagingEntries(in: root).isEmpty)
    }

    func testTinyAsrDownloadSkipsValidFileAndRepairsCorruptExistingFile() async throws {
        let root = try makeTempDir("tinyasr-retry")
        let destination = root.appendingPathComponent("tinyasr", isDirectory: true)
        try FileManager.default.createDirectory(at: destination, withIntermediateDirectories: true)
        let fixture = try makeTinyAsrFixture(in: root)
        try fixture.modelData.write(to: destination.appendingPathComponent(TinyASR.modelFile))
        try Data("corrupt".utf8).write(to: destination.appendingPathComponent(TinyASR.vadFile))

        let requestedLock = NSLock()
        var requestedURLs: [URL] = []
        let session = StubURLProtocol.makeSession { request in
            requestedLock.lock()
            requestedURLs.append(request.url!)
            requestedLock.unlock()
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, fixture.payloads[request.url!] ?? Data())
        }

        try await TinyASR.download(to: destination, session: session, environment: [:], assets: fixture.assets)
        XCTAssertEqual(requestedURLs, [fixture.assets[1].url])
        XCTAssertTrue(TinyASR.verifyFiles(in: destination, assets: fixture.assets))
        XCTAssertTrue(try stagingEntries(in: root).isEmpty)
    }

    func testTinyAsrDownloadFailsEarlyWhenEnvironmentOverrideIsSet() async throws {
        let root = try makeTempDir("tinyasr-env")
        let destination = root.appendingPathComponent("tinyasr", isDirectory: true)
        let fixture = try makeTinyAsrFixture(in: root)
        let overridePath = "/tmp/custom-tinyasr-dir"
        let requestedLock = NSLock()
        var requestCount = 0
        let session = StubURLProtocol.makeSession { request in
            requestedLock.lock()
            requestCount += 1
            requestedLock.unlock()
            return (HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!, Data())
        }

        do {
            try await TinyASR.download(
                to: destination,
                session: session,
                environment: [TinyASR.environmentKey: overridePath],
                assets: fixture.assets
            )
            XCTFail("expected environment override error")
        } catch let error as TinyASRError {
            XCTAssertEqual(error, .environmentOverrideActive(overridePath))
            XCTAssertTrue(error.localizedDescription.contains(overridePath))
        }
        XCTAssertEqual(requestCount, 0)
    }

    private func makeTempDir(_ prefix: String) throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func stagingEntries(in root: URL) throws -> [String] {
        let items = try FileManager.default.contentsOfDirectory(atPath: root.path)
        return items.filter { $0.hasPrefix("tinyasr-staging-") }
    }

    private func makeTinyAsrFixture(in root: URL) throws -> (
        modelData: Data,
        vadData: Data,
        assets: [TinyASR.Asset],
        payloads: [URL: Data]
    ) {
        let modelData = Data("stub-tinyasr-model-payload".utf8)
        let vadData = Data("stub-silero-vad-payload".utf8)
        let modelGz = try gzipCompress(modelData, in: root, name: "\(TinyASR.modelFile).gz")
        let vadGz = try gzipCompress(vadData, in: root, name: "\(TinyASR.vadFile).gz")

        let modelRawURL = root.appendingPathComponent("model.raw")
        let vadRawURL = root.appendingPathComponent("vad.raw")
        let modelGzURL = root.appendingPathComponent("model.gz")
        let vadGzURL = root.appendingPathComponent("vad.gz")
        try modelData.write(to: modelRawURL)
        try vadData.write(to: vadRawURL)
        try modelGz.write(to: modelGzURL)
        try vadGz.write(to: vadGzURL)

        let modelRemote = URL(string: "https://example.invalid/\(UUID().uuidString)/\(TinyASR.modelFile).gz")!
        let vadRemote = URL(string: "https://example.invalid/\(UUID().uuidString)/\(TinyASR.vadFile).gz")!
        let assets = [
            TinyASR.Asset(
                name: TinyASR.modelFile,
                compressedName: "\(TinyASR.modelFile).gz",
                compressedSize: Int64(modelGz.count),
                compressedSHA256: try TinyASR.sha256Hex(of: modelGzURL),
                extractedSHA256: try TinyASR.sha256Hex(of: modelRawURL),
                url: modelRemote
            ),
            TinyASR.Asset(
                name: TinyASR.vadFile,
                compressedName: "\(TinyASR.vadFile).gz",
                compressedSize: Int64(vadGz.count),
                compressedSHA256: try TinyASR.sha256Hex(of: vadGzURL),
                extractedSHA256: try TinyASR.sha256Hex(of: vadRawURL),
                url: vadRemote
            ),
        ]
        return (modelData, vadData, assets, [modelRemote: modelGz, vadRemote: vadGz])
    }

    private func gzipCompress(_ data: Data, in root: URL, name: String) throws -> Data {
        let input = root.appendingPathComponent("\(name).src")
        try data.write(to: input)
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/gzip")
        process.arguments = ["-c", input.path]
        process.standardOutput = pipe
        try process.run()
        let compressed = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        return compressed
    }

    func testCohereLanguageMapping() {
        XCTAssertEqual(SpeechModel.cohereLanguage(from: [.english]), .english)
        XCTAssertEqual(SpeechModel.cohereLanguage(from: [.french]), .french)
        XCTAssertEqual(SpeechModel.cohereLanguage(from: [.german]), .german)
        // Multiple or empty languages fall back to auto-detection (nil).
        XCTAssertNil(SpeechModel.cohereLanguage(from: []))
        XCTAssertNil(SpeechModel.cohereLanguage(from: [.english, .french]))
        // Languages outside Cohere's 14-language set fall back to auto-detection.
        XCTAssertNil(SpeechModel.cohereLanguage(from: [.russian]))
    }

    func testCohereSelectableAndActiveLanguages() {
        let supported = SpeechModel.cohere2Nano.selectableLanguages
        XCTAssertTrue(supported.contains(.english))
        XCTAssertFalse(supported.contains(.russian))
        XCTAssertEqual(SpeechModel.cohere2Nano.activeLanguages(from: [.english]), [.english])
        XCTAssertEqual(SpeechModel.cohere2Nano.activeLanguages(from: [.english, .french]), [])
        XCTAssertEqual(SpeechModel.cohere2Nano.activeLanguages(from: [.russian]), [])
        XCTAssertEqual(SpeechModel.v3.activeLanguages(from: [.english, .french]), [.english, .french])
    }

    /// The names are spelled out: they are what people have on disk.
    func testCohereCountsAsDownloadedOnlyWithAWholeSet() throws {
        let current = ["cohere_encoder_v3.mlmodelc", "cohere_decoder_cache_external_v5_int8.mlmodelc",
                       "cohere_cross_kv.mlmodelc", "vocab.json"]

        func exists(_ names: [String]) throws -> Bool {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oro-cohere-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
            return SpeechModel.cohereModelsExist(in: folder)
        }

        XCTAssertTrue(try exists(current))
        XCTAssertFalse(try exists([]))
        for missing in current {
            XCTAssertFalse(try exists(current.filter { $0 != missing }), "without \(missing)")
        }
        // The library takes the INT8 decoder wherever it finds it, and that one can't run without cohere_cross_kv.
        XCTAssertFalse(try exists([current[1]]))
    }
}

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    private static var handlers: [String: Handler] = [:]

    static func makeSession(handler: @escaping Handler) -> URLSession {
        let token = UUID().uuidString
        lock.lock()
        handlers[token] = handler
        lock.unlock()

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        config.httpAdditionalHeaders = ["X-Oro-Test-Token": token]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let token = request.value(forHTTPHeaderField: "X-Oro-Test-Token") ?? ""
        Self.lock.lock()
        let handler = Self.handlers[token]
        Self.lock.unlock()

        guard let handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (response, data) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}
