import Foundation
import XCTest
@testable import Oro
@testable import OroSpeech

final class TinyASRTests: XCTestCase {
    private func makeTempDir(_ prefix: String = "oro-tinyasr") throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("\(prefix)-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return dir
    }

    private func populateModels(in dir: URL, model: Bool = true, vad: Bool = true) throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if model { try Data().write(to: dir.appendingPathComponent(TinyASR.modelFile)) }
        if vad { try Data().write(to: dir.appendingPathComponent(TinyASR.vadFile)) }
    }

    func testResolverPrefersExplicitOverrideOverEnvironmentAndBundle() throws {
        let overrideDir = try makeTempDir("override")
        let envDir = try makeTempDir("env")
        let resourcesDir = try makeTempDir("resources")
        try populateModels(in: overrideDir)
        try populateModels(in: envDir)
        try populateModels(in: resourcesDir.appendingPathComponent(TinyASR.bundleSubdirectory))

        let resolved = try TinyASR.resolve(
            override: overrideDir,
            environment: [TinyASR.environmentKey: envDir.path],
            cacheDirectory: nil,
            bundleResources: resourcesDir
        )
        XCTAssertEqual(resolved.directory, overrideDir)
        XCTAssertEqual(resolved.model.lastPathComponent, TinyASR.modelFile)
        XCTAssertEqual(resolved.vad.lastPathComponent, TinyASR.vadFile)
    }

    func testResolverPrefersEnvironmentOverBundle() throws {
        let envDir = try makeTempDir("env")
        let resourcesDir = try makeTempDir("resources")
        try populateModels(in: envDir)
        try populateModels(in: resourcesDir.appendingPathComponent(TinyASR.bundleSubdirectory))

        let resolved = try TinyASR.resolve(
            override: nil,
            environment: [TinyASR.environmentKey: envDir.path],
            cacheDirectory: nil,
            bundleResources: resourcesDir
        )
        XCTAssertEqual(resolved.directory.standardizedFileURL.path, envDir.standardizedFileURL.path)
    }

    func testResolverPrefersCacheOverBundle() throws {
        let cacheDir = try makeTempDir("cache")
        let resourcesDir = try makeTempDir("resources")
        try populateModels(in: cacheDir)
        try populateModels(in: resourcesDir.appendingPathComponent(TinyASR.bundleSubdirectory))

        let resolved = try TinyASR.resolve(
            override: nil,
            environment: [:],
            cacheDirectory: cacheDir,
            bundleResources: resourcesDir
        )
        XCTAssertEqual(resolved.directory.standardizedFileURL.path, cacheDir.standardizedFileURL.path)
    }

    func testResolverFallsThroughPartlyFilledCacheToCompleteBundle() throws {
        let cacheDir = try makeTempDir("cache-partial")
        let resourcesDir = try makeTempDir("resources")
        let bundled = resourcesDir.appendingPathComponent(TinyASR.bundleSubdirectory)
        try populateModels(in: cacheDir, model: true, vad: false)
        try populateModels(in: bundled)

        let resolved = try TinyASR.resolve(
            override: nil,
            environment: [:],
            cacheDirectory: cacheDir,
            bundleResources: resourcesDir
        )
        XCTAssertEqual(resolved.directory.standardizedFileURL.path, bundled.standardizedFileURL.path)
    }

    func testResolverReportsMissingFilesPerSearchedDirectory() throws {
        let cacheDir = try makeTempDir("cache-partial")
        let resourcesDir = try makeTempDir("resources-empty")
        let bundled = resourcesDir.appendingPathComponent(TinyASR.bundleSubdirectory)
        try populateModels(in: cacheDir, model: true, vad: false)
        try FileManager.default.createDirectory(at: bundled, withIntermediateDirectories: true)

        XCTAssertThrowsError(try TinyASR.resolve(
            override: nil,
            environment: [:],
            cacheDirectory: cacheDir,
            bundleResources: resourcesDir
        )) { error in
            let message = error.localizedDescription
            XCTAssertTrue(message.contains(cacheDir.path))
            XCTAssertTrue(message.contains(bundled.path))
            XCTAssertTrue(message.contains("missing: \(TinyASR.vadFile)"))
            XCTAssertTrue(message.contains("missing: \(TinyASR.modelFile), \(TinyASR.vadFile)"))
        }
    }

    func testResolverFallsBackToBundleTinyAsrDirectory() throws {
        let resourcesDir = try makeTempDir("resources")
        let bundled = resourcesDir.appendingPathComponent(TinyASR.bundleSubdirectory)
        try populateModels(in: bundled)

        let resolved = try TinyASR.resolve(
            override: nil,
            environment: [:],
            cacheDirectory: nil,
            bundleResources: resourcesDir
        )
        XCTAssertEqual(resolved.directory.standardizedFileURL.path, bundled.standardizedFileURL.path)
    }

    func testResolverReportsMissingFilesClearlyWithoutSilentFallback() throws {
        let envDir = try makeTempDir("env-incomplete")
        let resourcesDir = try makeTempDir("resources-complete")
        try populateModels(in: envDir, model: true, vad: false)
        try populateModels(in: resourcesDir.appendingPathComponent(TinyASR.bundleSubdirectory))

        XCTAssertThrowsError(try TinyASR.resolve(
            override: nil,
            environment: [TinyASR.environmentKey: envDir.path],
            cacheDirectory: nil,
            bundleResources: resourcesDir
        )) { error in
            XCTAssertEqual(
                error as? TinyASRError,
                .missingResources(searched: [envDir.path], missingFiles: [TinyASR.vadFile])
            )
            XCTAssertTrue(error.localizedDescription.contains(TinyASR.vadFile))
            XCTAssertTrue(error.localizedDescription.contains(envDir.path))
        }
        XCTAssertFalse(TinyASR.isAvailable(
            override: nil,
            environment: [TinyASR.environmentKey: envDir.path],
            cacheDirectory: nil,
            bundleResources: resourcesDir
        ))
    }

    func testResolverReportsNoDirectoriesWhenUnconfigured() {
        XCTAssertThrowsError(try TinyASR.resolve(
            override: nil,
            environment: [:],
            cacheDirectory: nil,
            bundleResources: nil
        )) { error in
            XCTAssertEqual(
                error as? TinyASRError,
                .missingResources(searched: [], missingFiles: [TinyASR.modelFile, TinyASR.vadFile])
            )
        }
    }

    func testVerifyAndRepairCorruptFilesKeepsValidFileAndRemovesCorruptFile() throws {
        let dir = try makeTempDir("verify-repair")
        let goodData = Data("valid-model".utf8)
        let badData = Data("corrupt-vad".utf8)
        let goodHash = try writeAndHash(goodData, to: dir.appendingPathComponent(TinyASR.modelFile))
        try badData.write(to: dir.appendingPathComponent(TinyASR.vadFile))
        let expectedVadData = Data("valid-vad".utf8)
        let expectedVadFile = dir.appendingPathComponent("expected.vad")
        let expectedVadHash = try writeAndHash(expectedVadData, to: expectedVadFile)
        try? FileManager.default.removeItem(at: expectedVadFile)

        let assets = [
            TinyASR.Asset(
                name: TinyASR.modelFile,
                compressedName: "\(TinyASR.modelFile).gz",
                compressedSize: 100,
                compressedSHA256: "",
                extractedSHA256: goodHash,
                url: URL(string: "https://example.invalid/\(TinyASR.modelFile).gz")!
            ),
            TinyASR.Asset(
                name: TinyASR.vadFile,
                compressedName: "\(TinyASR.vadFile).gz",
                compressedSize: 50,
                compressedSHA256: "",
                extractedSHA256: expectedVadHash,
                url: URL(string: "https://example.invalid/\(TinyASR.vadFile).gz")!
            ),
        ]

        XCTAssertFalse(TinyASR.verifyFiles(in: dir, assets: assets))
        XCTAssertTrue(TinyASR.repairCorruptFiles(in: dir, assets: assets))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent(TinyASR.modelFile).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent(TinyASR.vadFile).path))

        try expectedVadData.write(to: dir.appendingPathComponent(TinyASR.vadFile))
        XCTAssertTrue(TinyASR.verifyFiles(in: dir, assets: assets))
        XCTAssertFalse(TinyASR.repairCorruptFiles(in: dir, assets: assets))
    }

    private func writeAndHash(_ data: Data, to url: URL) throws -> String {
        try data.write(to: url)
        return try TinyASR.sha256Hex(of: url)
    }

    func testPrepareAudioPrependsLeadSilenceSanitizesNonFiniteAndClampsSamples() {
        let input: [Float] = [0.25, .nan, -0.5, .infinity, -.infinity, 1.5, -2.0, 1.0, -1.0]
        let prepared = TinyASREngine.prepareAudio(input, leadSilenceSamples: 4)
        XCTAssertEqual(prepared, [0, 0, 0, 0, 0.25, 0, -0.5, 0, 0, 1.0, -1.0, 1.0, -1.0])
        XCTAssertEqual(TinyASREngine.prepareAudio([0.1], leadSilenceSamples: TinyASR.leadSilenceSamples).count, 9_601)
        XCTAssertEqual(TinyASREngine.prepareAudio([0.5], leadSilenceSamples: -3), [0.5])
    }

    func testInspectAudioAndSanitizeIntoScratch() {
        XCTAssertFalse(TinyASREngine.inspectAudio([]).hasSignal)
        XCTAssertFalse(TinyASREngine.inspectAudio([]).needsSanitize)
        XCTAssertFalse(TinyASREngine.inspectAudio([0, 1e-6, -1e-6]).hasSignal)
        XCTAssertFalse(TinyASREngine.inspectAudio([0, 1e-6, -1e-6]).needsSanitize)
        let normal = TinyASREngine.inspectAudio([0, 0.5, -1.0, 1.0])
        XCTAssertTrue(normal.hasSignal)
        XCTAssertFalse(normal.needsSanitize)
        let overflowOnly = TinyASREngine.inspectAudio([2.0])
        XCTAssertTrue(overflowOnly.hasSignal)
        XCTAssertTrue(overflowOnly.needsSanitize)
        let nonFinite = TinyASREngine.inspectAudio([0, .nan])
        XCTAssertFalse(nonFinite.hasSignal)
        XCTAssertTrue(nonFinite.needsSanitize)

        var scratch: [Float] = []
        TinyASREngine.sanitize([0.25, .nan, 1.5, -2.0, .infinity], into: &scratch)
        XCTAssertEqual(scratch, [0.25, 0, 1.0, -1.0, 0])
        let capacityBefore = scratch.capacity
        TinyASREngine.sanitize([-0.5, .infinity], into: &scratch)
        XCTAssertEqual(scratch, [-0.5, 0])
        XCTAssertEqual(scratch.capacity, capacityBefore)
    }

    func testContextFromTermsAndScoreSanitization() {
        XCTAssertNil(TinyASRContext.from(terms: []))
        XCTAssertNil(TinyASRContext.from(terms: ["", "   \n "]))
        XCTAssertEqual(
            TinyASRContext.from(terms: [" Kubernetes ", "", "PostgreSQL"]),
            TinyASRContext(description: "Kubernetes, PostgreSQL")
        )
        XCTAssertTrue(TinyASRContext().isEmpty)
        XCTAssertFalse(TinyASRContext(description: "Kubernetes").isEmpty)

        XCTAssertEqual(TinyASREngine.sanitizedContextScore(.nan), 0)
        XCTAssertEqual(TinyASREngine.sanitizedContextScore(.infinity), 0)
        XCTAssertEqual(TinyASREngine.sanitizedContextScore(-.infinity), 0)
        XCTAssertEqual(TinyASREngine.sanitizedContextScore(-1.5), 0)
        XCTAssertEqual(TinyASREngine.sanitizedContextScore(0), 0)
        XCTAssertEqual(TinyASREngine.sanitizedContextScore(2.25), 2.25)
    }

    func testJoinWordsHandlesSpacingAndJoinFlagAcrossChunks() throws {
        let chunks = [
            #"[{"text":"Hello,","start":0.10,"end":0.40},{"text":"world","start":0.45,"end":0.80}]"#,
            #"[{"text":"!","start":0.80,"end":0.85,"join":true},{"text":"Next","start":1.00,"end":1.20}]"#,
        ]
        XCTAssertEqual(try TinyASREngine.joinWords(from: chunks), "Hello, world! Next")
        XCTAssertEqual(try TinyASREngine.joinWords(from: []), "")
    }

    func testContainsSpeechUses20msRMSGateIgnoringClicksAndLowLevelNoise() {
        let frame = TinyASREngine.speechFrameSamples
        XCTAssertEqual(frame, 320)

        // Silence and sub-threshold continuous noise do not trip sawSpeech.
        let silence = [Float](repeating: 0, count: frame * 4)
        XCTAssertFalse(TinyASREngine.containsSpeech(silence[...]))

        let lowNoise = [Float](repeating: 0.004, count: frame * 4)
        XCTAssertFalse(TinyASREngine.containsSpeech(lowNoise[...]))

        // A single click spike (0.05) in a 320-sample frame has RMS 0.05/sqrt(320) ~= 0.0028 < 0.005.
        var singleClick = [Float](repeating: 0.001, count: frame * 4)
        singleClick[frame + 17] = 0.05
        XCTAssertFalse(TinyASREngine.containsSpeech(singleClick[...]))

        // Sub-frame audio never qualifies.
        let tooShort = [Float](repeating: 0.2, count: frame - 1)
        XCTAssertFalse(TinyASREngine.containsSpeech(tooShort[...]))

        // One 20 ms speech frame after click/noise trips sawSpeech, including non-zero ArraySlice startIndex.
        var clickThenSpeech = singleClick
        for i in (frame * 2)..<(frame * 3) {
            clickThenSpeech[i] = 0.02
        }
        XCTAssertTrue(TinyASREngine.containsSpeech(clickThenSpeech[...]))
        XCTAssertFalse(TinyASREngine.containsSpeech(clickThenSpeech[0..<(frame * 2)]))
        XCTAssertTrue(TinyASREngine.containsSpeech(clickThenSpeech[(frame * 2)..<(frame * 3)]))
    }

    func testBackendTinyAsrLoadsTranscribesAndAppliesWordFixes() async throws {
        let files: TinyASR.Files
        do {
            files = try TinyASR.resolve()
        } catch {
            throw XCTSkip("TinyASR models unavailable (set \(TinyASR.environmentKey)): \(error.localizedDescription)")
        }

        let wordsFile = try makeTempDir("words").appendingPathComponent("words.txt")
        try "meeting -> standup\n".write(to: wordsFile, atomically: true, encoding: .utf8)

        let speech = Speech(
            words: wordsFile,
            tinyAsr: files.directory,
            listening: true,
            endSilence: Int(0.3 * Double(sampleRate)),
            warmUpSilence: sampleRate,
            log: { _ in }
        )
        try await speech.load(.tinyAsr)
        try await speech.warmUp()

        // Silence produces empty output without crashing.
        let silent = try await speech.write([Float](repeating: 0, count: sampleRate))
        XCTAssertEqual(silent, "")

        // Synthesize a short clip with macOS `say` and transcribe end-to-end.
        let aiff = try makeTempDir("audio").appendingPathComponent("sample.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", aiff.path, "Please schedule the meeting for tomorrow morning."]
        try say.run()
        say.waitUntilExit()
        try XCTSkipUnless(say.terminationStatus == 0, "macOS say failed")

        let samples = try Speech.samples(inFile: aiff.path)
        let text = try await speech.write(samples)
        XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(text.lowercased().contains("tomorrow"), "unexpected transcript: \(text)")
        XCTAssertTrue(text.lowercased().contains("standup"), "expected words.txt fix in: \(text)")
    }

    func testTinyASREngineLoadsAsyncAndAppliesContextBiasingSafely() async throws {
        let files: TinyASR.Files
        do {
            files = try TinyASR.resolve()
        } catch {
            throw XCTSkip("TinyASR models unavailable (set \(TinyASR.environmentKey)): \(error.localizedDescription)")
        }

        let engine = try await TinyASREngine.load(
            modelURL: files.model,
            vadURL: files.vad,
            queueLabel: "test.tinyAsr.context"
        )

        let aiff = try makeTempDir("audio-ctx").appendingPathComponent("context.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", aiff.path, "Please deploy the Kubernetes cluster with PostgreSQL."]
        try say.run()
        say.waitUntilExit()
        try XCTSkipUnless(say.terminationStatus == 0, "macOS say failed")

        let samples = try Speech.samples(inFile: aiff.path)
        let biased = try await engine.transcribe(
            samples,
            context: TinyASRContext(description: "Kubernetes, PostgreSQL", score: .nan)
        )
        XCTAssertFalse(biased.isEmpty)
        XCTAssertTrue(biased.lowercased().contains("kubernetes"), "expected biased term in: \(biased)")
        XCTAssertTrue(biased.lowercased().contains("postgresql"), "expected biased term in: \(biased)")
    }

    func testStreamingSessionLifecycleAndCancel() async throws {
        let files: TinyASR.Files
        do {
            files = try TinyASR.resolve()
        } catch {
            throw XCTSkip("TinyASR models unavailable (set \(TinyASR.environmentKey)): \(error.localizedDescription)")
        }

        let wordsFile = try makeTempDir("words-stream").appendingPathComponent("words.txt")
        try "meeting -> standup\n".write(to: wordsFile, atomically: true, encoding: .utf8)

        let speech = Speech(
            words: wordsFile,
            tinyAsr: files.directory,
            listening: false,
            endSilence: Int(0.3 * Double(sampleRate)),
            warmUpSilence: sampleRate,
            log: { _ in }
        )
        try await speech.load(.tinyAsr)

        let aiff = try makeTempDir("audio-stream").appendingPathComponent("stream.aiff")
        let say = Process()
        say.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        say.arguments = ["-o", aiff.path, "Please schedule the meeting for tomorrow morning."]
        try say.run()
        say.waitUntilExit()
        try XCTSkipUnless(say.terminationStatus == 0, "macOS say failed")

        let samples = try Speech.samples(inFile: aiff.path)
        let startedSession = try await speech.startStream(languages: [.init(rawValue: "fr")!])
        let session = try XCTUnwrap(startedSession)
        // Push 1s of leading silence before speech to guard against dropping the opening clause.
        session.push([Float](repeating: 0, count: sampleRate))
        let chunkSize = sampleRate / 10
        var offset = 0
        while offset < samples.count {
            let end = min(samples.count, offset + chunkSize)
            Array(samples[offset..<end]).withUnsafeBufferPointer { session.push($0) }
            offset = end
        }
        await session.flush()
        let text = try await session.finish()
        XCTAssertFalse(text.isEmpty)
        XCTAssertTrue(text.lowercased().contains("please"), "expected opening word after leading silence: \(text)")
        XCTAssertTrue(text.lowercased().contains("tomorrow"), "unexpected streaming transcript: \(text)")
        XCTAssertTrue(text.lowercased().contains("standup"), "expected words.txt fix in streaming transcript: \(text)")

        // Cancelling a live session frees it cleanly so finish() throws sessionFailed.
        let startedCancelled = try await speech.startStream()
        let cancelled = try XCTUnwrap(startedCancelled)
        cancelled.push([Float](repeating: 0, count: chunkSize))
        cancelled.cancel()
        do {
            _ = try await cancelled.finish()
            XCTFail("expected finish() on cancelled session to throw")
        } catch let error as TinyASRError {
            if case .sessionFailed = error {
                // expected
            } else {
                XCTFail("unexpected TinyASRError: \(error)")
            }
        }
    }
}
