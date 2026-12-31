import XCTest
import OroCore

@MainActor
final class SharedLoadTests: XCTestCase {
    private actor Counter {
        var loads = 0
        func next() -> Int { loads += 1; return loads }
    }

    private struct Broken: Error {}

    func testConcurrentAsksShareOneLoadThatIsKept() async throws {
        let shared = SharedLoad<Int, Int>()
        let counter = Counter()
        let load: @Sendable () async throws -> Int = {
            try await Task.sleep(nanoseconds: 20_000_000)
            return await counter.next()
        }
        async let first = shared.value(for: 1, load: load)
        async let second = shared.value(for: 1, load: load)
        let both = try await [first, second]
        XCTAssertEqual(both, [1, 1])
        let later = try await shared.value(for: 1, load: load)
        XCTAssertEqual(later, 1)
    }

    func testAChangedStampOrADropLoadsAgain() async throws {
        let shared = SharedLoad<Int, Int>()
        let counter = Counter()
        let load: @Sendable () async throws -> Int = { await counter.next() }
        let first = try await shared.value(for: 1, load: load)
        let changed = try await shared.value(for: 2, load: load)
        shared.drop()
        let dropped = try await shared.value(for: 2, load: load)
        XCTAssertEqual([first, changed, dropped], [1, 2, 3])
    }

    func testAFailedLoadIsTriedAgain() async throws {
        let shared = SharedLoad<Int, Int>()
        do {
            _ = try await shared.value(for: 1) { throw Broken() }
            XCTFail("the load should have failed")
        } catch {}
        let retried = try await shared.value(for: 1) { 7 }
        XCTAssertEqual(retried, 7)
    }
}
