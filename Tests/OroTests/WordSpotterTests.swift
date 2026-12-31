import CoreML
import FluidAudio
import XCTest
import os
@testable import Oro
import OroCore
@testable import OroSpeech

/// These use the word-spotting models already on this Mac, only ever reading
/// them, and are skipped where they aren't downloaded.
final class WordSpotterTests: XCTestCase {
    override func setUp() async throws {
        try XCTSkipUnless(WordSpotter.isDownloaded, "the word-spotting models aren't downloaded")
    }

    private func speech(listening: Bool = true, words: URL = URL(fileURLWithPath: "/nonexistent"),
                        build: Speech.Build? = nil) -> Speech {
        let load: @Sendable (SpeechModel) async throws -> Backend = { try await $0.loadBackend() }
        guard let build else { return Speech(words: words, listening: listening, load: load) }
        return Speech(words: words, listening: listening, load: load, build: build)
    }

    private func timings(_ text: String) -> [TokenTiming] {
        text.split(separator: " ").enumerated().map { index, word in
            TokenTiming(token: " " + word, tokenId: index, startTime: Double(index) * 0.4,
                        endTime: Double(index) * 0.4 + 0.3, confidence: 0.9)
        }
    }

    func testTheSecondModelRunsOnlyForTextCloseToAWord() async throws {
        let found = try await speech().session(for: Words("Kubernetes"))
        let session = try XCTUnwrap(found)
        let audio = [Float](repeating: 0, count: 2 * sampleRate)

        let far = Stages()
        let unchanged = await session.boost("open the window", timings: timings("open the window"),
                                            audio: audio, mark: far.mark)
        XCTAssertEqual(unchanged, "open the window")
        XCTAssertEqual(far.milliseconds(.wordSpotter), 0)

        let near = Stages()
        _ = await session.boost("restart kubernetis now", timings: timings("restart kubernetis now"),
                                audio: audio, mark: near.mark)
        XCTAssertGreaterThan(near.milliseconds(.wordSpotter), 0)
    }

    func testModelsAreLoadedOnceUntilReleasedOrReplaced() async throws {
        let files = FileManager.default
        let real = CtcModels.defaultCacheDirectory()
        let folder = files.temporaryDirectory.appendingPathComponent("oro-ctc-\(UUID().uuidString)")
        let copy = folder.appendingPathComponent(real.lastPathComponent)
        try files.createDirectory(at: folder, withIntermediateDirectories: true)
        try files.copyItem(at: real, to: copy)
        defer { try? files.removeItem(at: folder) }

        let speech = speech()
        @Sendable func load() async throws -> CtcModels? { try await speech.spotterModels(at: copy) }
        async let one = load()
        async let two = load()
        let first = try await one
        let shared = try await two
        let kept = try await load()
        let encoder = try XCTUnwrap(first?.encoder)
        XCTAssertTrue(shared?.encoder === encoder)
        XCTAssertTrue(kept?.encoder === encoder)

        await speech.listen(true)
        let released = try await load()
        XCTAssertFalse(released?.encoder === encoder)

        try files.removeItem(at: copy)
        let deleted = try await load()
        XCTAssertNil(deleted)

        // Replaced without a look in between, as a fresh download would be.
        try files.copyItem(at: real, to: copy)
        let before = try await load()
        try files.removeItem(at: copy)
        try files.copyItem(at: real, to: copy)
        let after = try await load()
        XCTAssertNotNil(after)
        XCTAssertFalse(after?.encoder === before?.encoder)
    }

    /// The models a build loads, when by then no spotter is wanted: switched off and then failing,
    /// or the list emptied just before.
    func testAnUnwantedBuildKeepsNoModels() async throws {
        let list = FileManager.default.temporaryDirectory.appendingPathComponent("oro-words-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: list) }
        for fails in [true, false] {
            try "Kubernetes".write(to: list, atomically: true, encoding: .utf8)
            let loaded = OSAllocatedUnfairLock<MLModel?>(uncheckedState: nil)
            let speech = speech(words: list) { speech, _ in
                if fails {
                    await speech.listen(false)
                } else {
                    try "".write(to: list, atomically: true, encoding: .utf8)
                    await speech.readWords(for: .v3)
                }
                let encoder = try await speech.spotterModels()?.encoder
                loaded.withLockUnchecked { $0 = encoder }
                if fails { throw CocoaError(.fileReadUnknown) }
                return nil
            }
            await speech.readWords(for: .v3)
            let next = try await speech.spotterModels()?.encoder
            let first = loaded.withLockUnchecked { $0 }
            XCTAssertFalse(try XCTUnwrap(first) === XCTUnwrap(next), "fails \(fails)")
        }
    }

    func testSwitchingListeningForWordsLetsTheModelsGo() async throws {
        let speech = speech(listening: false)
        let first = try await speech.spotterModels()?.encoder
        await speech.listen(false)
        let second = try await speech.spotterModels()?.encoder
        XCTAssertFalse(try XCTUnwrap(first) === XCTUnwrap(second))
    }
}
