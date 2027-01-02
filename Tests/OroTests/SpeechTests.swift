import XCTest
import os
@testable import OroSpeech

/// What `Speech` keeps straight while calls overlap. No model is loaded: stand-ins
/// wait at gates the test opens.
final class SpeechTests: XCTestCase {
    /// Holds whoever arrives until `open`, and says when someone has.
    private actor Gate {
        private var isOpen = false
        private var arrivals = 0
        private var held: [CheckedContinuation<Void, Never>] = []
        private var watching: [CheckedContinuation<Void, Never>] = []

        func pass() async {
            arrivals += 1
            watching.forEach { $0.resume() }
            watching = []
            if !isOpen { await withCheckedContinuation { held.append($0) } }
        }

        func reached() async {
            if arrivals == 0 { await withCheckedContinuation { watching.append($0) } }
        }

        func open() {
            isOpen = true
            held.forEach { $0.resume() }
            held = []
        }
    }

    private var list: URL!

    override func setUpWithError() throws {
        list = FileManager.default.temporaryDirectory.appendingPathComponent("oro-words-\(UUID().uuidString)")
        try "Kubernetes".write(to: list, atomically: true, encoding: .utf8)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: list)
    }

    /// A model that writes its own name, through the spotter when it is given one.
    private static func model(_ name: String) -> Backend {
        Backend(spots: true) { audio, _, spotter, _, mark in
            return await spotter?(name, [], audio, mark) ?? name
        } warmUp: { _ in }
    }

    private static let boosted: Spotter = { text, _, _, _ in text + " boosted" }

    private func speech(load: @escaping @Sendable (SpeechModel) async throws -> Backend = { model($0.rawValue) },
                        build: @escaping Speech.Build = { _, _ in nil }) -> Speech {
        Speech(words: list, listening: true, load: load, build: build)
    }

    /// The switch lands while the write is still waiting for the spotter, before any model has its audio.
    func testAWriteUnderWayFinishesOnTheModelItStartedWith() async throws {
        let gate = Gate()
        let speech = speech(build: { _, _ in await gate.pass(); return nil })
        try await speech.load(.v3)
        async let first = speech.write([0])
        await gate.reached()
        try await speech.load(.v2)
        await gate.open()
        let under = try await first
        let next = try await speech.write([0])
        XCTAssertEqual([under, next], ["v3", "v2"])
    }

    func testASlowLoadThatWasCancelledNeverReplacesANewerOne() async throws {
        let gate = Gate()
        let speech = speech(load: {
            if $0 == .v3 { await gate.pass() }
            return Self.model($0.rawValue)
        })
        let slow = Task { try await speech.load(.v3) }
        await gate.reached()
        slow.cancel()
        try await speech.load(.v2)
        await gate.open()
        let finished = await slow.result
        XCTAssertThrowsError(try finished.get())
        let text = try await speech.write([0])
        XCTAssertEqual(text, "v2")
    }

    func testASpotterBuiltAsListeningIsSwitchedOffIsNotUsed() async throws {
        let gate = Gate()
        let speech = speech(build: { _, _ in await gate.pass(); return Self.boosted })
        try await speech.load(.v3)
        async let waiting = speech.write([0])
        await gate.reached()
        await speech.listen(false)
        await gate.open()
        let during = try await waiting
        let after = try await speech.write([0])
        XCTAssertEqual([during, after], ["v3", "v3"])
    }

    func testASpotterBuiltAsTheWordListIsEmptiedIsNotUsed() async throws {
        let gate = Gate()
        let speech = speech(build: { _, _ in await gate.pass(); return Self.boosted })
        try await speech.load(.v3)
        async let waiting = speech.write([0])
        await gate.reached()
        try "".write(to: list, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 60)], ofItemAtPath: list.path)
        await speech.readWords(for: .v3)
        await gate.open()
        let during = try await waiting
        let after = try await speech.write([0])
        XCTAssertEqual([during, after], ["v3", "v3"])
    }

    func testTwoWritesShareOneSpotterBuild() async throws {
        let gate = Gate()
        let builds = OSAllocatedUnfairLock(initialState: 0)
        let speech = speech(build: { _, _ in
            builds.withLock { $0 += 1 }
            await gate.pass()
            return Self.boosted
        })
        try await speech.load(.v3)
        let first = Task { try await speech.write([0]) }
        await gate.reached()
        let second = Task { try await speech.write([0]) }
        // Lets the second write reach the spotter while the build is still held.
        try await Task.sleep(for: .milliseconds(200))
        await gate.open()
        let texts = [try await first.value, try await second.value]
        XCTAssertEqual(texts, ["v3 boosted", "v3 boosted"])
        XCTAssertEqual(builds.withLock { $0 }, 1)
    }

    func testContextTermsArePassedWithoutWordSpotterAndExcludeDeletions() async throws {
        try "postgres -> PostgreSQL\num ->\nKubernetes\n".write(to: list, atomically: true, encoding: .utf8)
        let seen = OSAllocatedUnfairLock(initialState: [String]())
        let backend = Backend(spots: false) { _, _, _, terms, _ in
            seen.withLock { $0 = terms }
            return "ok"
        } warmUp: { _ in }
        let speech = Speech(words: list, listening: false, load: { _ in backend })
        try await speech.load(.tinyAsr)
        let text = try await speech.write([0])
        XCTAssertEqual(text, "ok")
        XCTAssertEqual(seen.withLock { $0 }, ["Kubernetes", "PostgreSQL"])
    }

    func testWriteAndWarmUpThrowBeforeAModelIsLoaded() async {
        let speech = speech()
        do {
            _ = try await speech.write([0])
            XCTFail("expected write to throw before load")
        } catch let error as SpeechError {
            XCTAssertEqual(error, .modelNotLoaded)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
        do {
            try await speech.warmUp()
            XCTFail("expected warmUp to throw before load")
        } catch let error as SpeechError {
            XCTAssertEqual(error, .modelNotLoaded)
        } catch {
            XCTFail("unexpected error: \(error)")
        }
    }

    func testStartStreamReturnsNilForBatchBackendAndAppliesWordFixesForStreamingBackend() async throws {
        try "meeting -> standup\nKubernetes\n".write(to: list, atomically: true, encoding: .utf8)

        let batchSpeech = speech()
        try await batchSpeech.load(.v3)
        let batchSession = try await batchSpeech.startStream()
        XCTAssertNil(batchSession)

        let events = OSAllocatedUnfairLock(initialState: [String]())
        let streamBackend = Backend(
            spots: false,
            stream: StreamingBackend(
                start: { id, _, terms in
                    events.withLock { $0.append("start:\(id):\(terms.joined(separator: ","))") }
                },
                push: { id, samples in
                    events.withLock { $0.append("push:\(id):\(samples.count)") }
                },
                flush: {
                    events.withLock { $0.append("flush") }
                },
                finish: { id, endSilence, _ in
                    events.withLock { $0.append("finish:\(id):\(endSilence)") }
                    return "  join the meeting  "
                },
                cancel: { id in
                    events.withLock { $0.append("cancel:\(id)") }
                }
            ),
            write: { _, _, _, _, _ in "batch" },
            warmUp: { _ in }
        )
        let streamingSpeech = Speech(words: list, listening: false, endSilence: 4800, load: { _ in streamBackend })
        try await streamingSpeech.load(.tinyAsr)

        let firstStream = try await streamingSpeech.startStream()
        let session = try XCTUnwrap(firstStream)
        session.push([0.1, 0.2, 0.3])
        await session.flush()
        let text = try await session.finish()
        XCTAssertEqual(text, "join the standup")

        let secondStream = try await streamingSpeech.startStream()
        let second = try XCTUnwrap(secondStream)
        second.cancel()

        XCTAssertEqual(
            events.withLock { $0 },
            ["start:1:Kubernetes,standup", "push:1:3", "flush", "finish:1:4800", "start:2:Kubernetes,standup", "cancel:2"]
        )
    }
}
