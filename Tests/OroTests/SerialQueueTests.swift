import OroCore
import XCTest

final class SerialQueueTests: XCTestCase {
    private actor Log {
        var lines: [String] = []
        func add(_ line: String) { lines.append(line) }
    }

    @MainActor
    func testEachJobEndsBeforeTheNextStarts() async {
        let queue = SerialQueue(), log = Log()
        let done = expectation(description: "all run")
        done.expectedFulfillmentCount = 5
        for job in 0..<5 {
            queue.add {
                await log.add("start \(job)")
                // The earlier the job, the longer it takes: side by side they would end in reverse.
                try? await Task.sleep(for: .milliseconds(10 * (5 - job)))
                await log.add("end \(job)")
                done.fulfill()
            }
        }
        await fulfillment(of: [done], timeout: 5)
        let lines = await log.lines
        XCTAssertEqual(lines, (0..<5).flatMap { ["start \($0)", "end \($0)"] })
    }
}
