import OroCore
import OroSpeech
import XCTest
import os
@testable import Oro

/// Model-free tests for `Take` streaming attach/detach ordering, microphone restart
/// fallback, and empty-stream batch fallback.
final class TakeTests: XCTestCase {
    private final class RecordedStream: @unchecked Sendable {
        let pushed = OSAllocatedUnfairLock(initialState: [[Float]]())
        let cancelled = OSAllocatedUnfairLock(initialState: 0)
        let finished = OSAllocatedUnfairLock(initialState: 0)
        private let finishResult: Result<String, Error>

        init(finishResult: Result<String, Error> = .success("streamed")) {
            self.finishResult = finishResult
        }

        func makeSession(id: UInt64 = 1) -> StreamSession {
            StreamSession(
                id: id,
                push: { [weak self] chunk in
                    self?.pushed.withLock { $0.append(chunk) }
                },
                finish: { [weak self] _ in
                    self?.finished.withLock { $0 += 1 }
                    guard let self else { return "" }
                    return try self.finishResult.get()
                },
                cancel: { [weak self] in
                    self?.cancelled.withLock { $0 += 1 }
                }
            )
        }
    }

    func testAttachReplaysPriorSamplesAndForwardsSubsequentInOrder() {
        let take = Take(id: 7)
        let recorded = RecordedStream()

        take.appendSamples([0.1, 0.2])
        XCTAssertTrue(take.attachStream(recorded.makeSession()))
        take.appendSamples([0.3, 0.4])
        let detached = take.detachStream()
        XCTAssertNotNil(detached)
        take.appendSamples([0.5])

        XCTAssertEqual(recorded.pushed.withLock { $0 }, [[0.1, 0.2], [0.3, 0.4]])
        XCTAssertEqual(take.drainSamples(), [0.1, 0.2, 0.3, 0.4, 0.5])
        XCTAssertNil(take.detachStream())
    }

    func testDetachBeforeAttachRejectsSessionAndPreventsPush() {
        let take = Take(id: 8)
        let recorded = RecordedStream()

        take.appendSamples([0.1, 0.2])
        XCTAssertNil(take.detachStream())
        XCTAssertFalse(take.attachStream(recorded.makeSession()))
        take.appendSamples([0.3])

        XCTAssertTrue(recorded.pushed.withLock { $0 }.isEmpty)
        XCTAssertEqual(take.drainSamples(), [0.1, 0.2, 0.3])
    }

    func testMicrophoneRestartCancelsStreamAndFallsBackToBatch() async {
        let take = Take(id: 9)
        let recorded = RecordedStream(finishResult: .success("partial"))
        let batchCalls = OSAllocatedUnfairLock(initialState: 0)

        // First opening is normal startup.
        XCTAssertFalse(take.noteMicrophoneOpening())
        XCTAssertTrue(take.attachStream(recorded.makeSession()))
        take.appendSamples([0.2, 0.3])

        // Second opening mid-take signals a microphone restart.
        XCTAssertTrue(take.noteMicrophoneOpening())
        take.detachStream()?.cancel()
        take.appendSamples([0.4, 0.5])

        // Late attach attempts after restart are rejected.
        let late = RecordedStream()
        XCTAssertFalse(take.attachStream(late.makeSession(id: 2)))

        let raw = take.drainSamples()
        let stream = take.detachStream()
        XCTAssertNil(stream)
        XCTAssertEqual(recorded.cancelled.withLock { $0 }, 1)
        XCTAssertEqual(recorded.pushed.withLock { $0 }, [[0.2, 0.3]])
        XCTAssertEqual(raw, [0.2, 0.3, 0.4, 0.5])

        let transcript = await Take.transcribe(
            rawSamples: raw,
            stream: stream,
            stages: take.stages,
            trim: { $0 },
            batchWrite: { audio, _ in
                batchCalls.withLock { $0 += 1 }
                XCTAssertEqual(audio, [0.2, 0.3, 0.4, 0.5])
                return "batch fallback"
            }
        )
        XCTAssertEqual(transcript, .text("batch fallback"))
        XCTAssertEqual(batchCalls.withLock { $0 }, 1)
    }

    func testEmptyStreamResultFallsBackToBatchWrite() async {
        let recorded = RecordedStream(finishResult: .success(""))
        let batchCalls = OSAllocatedUnfairLock(initialState: 0)
        let samples = [Float](repeating: 0.05, count: 640)

        let transcript = await Take.transcribe(
            rawSamples: samples,
            stream: recorded.makeSession(),
            stages: Stages(),
            trim: { $0 },
            batchWrite: { audio, _ in
                batchCalls.withLock { $0 += 1 }
                XCTAssertEqual(audio.count, samples.count)
                return "recovered short utterance"
            }
        )
        XCTAssertEqual(transcript, .text("recovered short utterance"))
        XCTAssertEqual(recorded.finished.withLock { $0 }, 1)
        XCTAssertEqual(batchCalls.withLock { $0 }, 1)
    }

    func testEmptyStreamResultOnTrueSilenceReturnsSilenceWithoutBatchWrite() async {
        let recorded = RecordedStream(finishResult: .success(""))
        let batchCalls = OSAllocatedUnfairLock(initialState: 0)
        let silence = [Float](repeating: 0, count: 640)

        let transcript = await Take.transcribe(
            rawSamples: silence,
            stream: recorded.makeSession(),
            stages: Stages(),
            trim: { _ in [] },
            batchWrite: { _, _ in
                batchCalls.withLock { $0 += 1 }
                return "should not run"
            }
        )
        XCTAssertEqual(transcript, .silence)
        XCTAssertEqual(recorded.finished.withLock { $0 }, 1)
        XCTAssertEqual(batchCalls.withLock { $0 }, 0)
    }

    func testNonEmptyStreamResultSkipsBatchWrite() async {
        let recorded = RecordedStream(finishResult: .success("hello world"))
        let batchCalls = OSAllocatedUnfairLock(initialState: 0)

        let transcript = await Take.transcribe(
            rawSamples: [Float](repeating: 0.05, count: 640),
            stream: recorded.makeSession(),
            stages: Stages(),
            trim: { $0 },
            batchWrite: { _, _ in
                batchCalls.withLock { $0 += 1 }
                return "should not run"
            }
        )
        XCTAssertEqual(transcript, .text("hello world"))
        XCTAssertEqual(recorded.finished.withLock { $0 }, 1)
        XCTAssertEqual(batchCalls.withLock { $0 }, 0)
    }

    func testStreamErrorCancelsAndFallsBackToBatchWrite() async {
        struct Boom: Error {}
        let recorded = RecordedStream(finishResult: .failure(Boom()))
        let batchCalls = OSAllocatedUnfairLock(initialState: 0)
        let errors = OSAllocatedUnfairLock(initialState: [String]())

        let transcript = await Take.transcribe(
            rawSamples: [Float](repeating: 0.05, count: 640),
            stream: recorded.makeSession(),
            stages: Stages(),
            trim: { $0 },
            batchWrite: { _, _ in
                batchCalls.withLock { $0 += 1 }
                return "after error"
            },
            onError: { msg in errors.withLock { $0.append(msg) } }
        )
        XCTAssertEqual(transcript, .text("after error"))
        XCTAssertEqual(recorded.cancelled.withLock { $0 }, 1)
        XCTAssertEqual(batchCalls.withLock { $0 }, 1)
        XCTAssertEqual(errors.withLock { $0 }.count, 1)
    }
}
