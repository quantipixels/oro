import OroCore
import XCTest

/// Time only moves when a timer fires or a fake read takes a while.
private final class Clock {
    var now: TimeInterval = 100
    var early: TimeInterval = 0  // how much before its time a timer fires
    private var timers: [(due: TimeInterval, work: () -> Void)] = []
    var poll: Poll { Poll(now: { self.now }, after: { self.timers.append((self.now + $0, $1)) }) }

    func run() {
        var fired = 0
        while !timers.isEmpty, fired < 1000 {
            XCTAssertEqual(timers.count, 1, "looks piled up")
            let timer = timers.removeFirst()
            now = max(now, timer.due - early)
            timer.work()
            fired += 1
        }
        XCTAssertTrue(timers.isEmpty, "never gave up")
    }
}

final class PasteTimingTests: XCTestCase {
    /// Runs one check, with reads that take `slow` and answer `cursor` for the time since the paste.
    /// Returns when each read began, the answer, and when it came.
    private func check(early: [TimeInterval] = [0.02, 0.05, 0.1], slow: TimeInterval = 0,
                       timersEarly: TimeInterval = 0, cursor: @escaping (TimeInterval) -> Int?)
        -> (looked: [Int], landed: Bool??, after: Int) {
        let clock = Clock(), start = clock.now
        clock.early = timersEarly
        var looked: [Int] = []
        var landed: Bool??
        var after = 0
        func ms() -> Int { Int(((clock.now - start) * 1000).rounded()) }
        clock.poll.cursor(reaches: 7, early: early, every: 0.15, times: 4, read: { got in
            looked.append(ms())
            let began = clock.now - start
            clock.now += slow
            got(cursor(began))
        }, done: {
            XCTAssertTrue(landed == nil, "answered twice")
            landed = .some($0)
            after = ms()
        })
        clock.run()
        return (looked, landed, after)
    }

    func testAQuickAppIsConfirmedAtTheFirstLook() {
        let result = check { _ in 7 }
        XCTAssertEqual(result.looked, [20])
        XCTAssertEqual(result.landed, .some(true))
    }

    func testASlowerAppIsConfirmedAtTheNextLookAfterItInserts() {
        let result = check { $0 < 0.08 ? 0 : 7 }
        XCTAssertEqual(result.looked, [20, 50, 100])
        XCTAssertEqual(result.landed, .some(true))
    }

    func testItNeverGivesUpBeforeTheLastLook() {
        let result = check { _ in 0 }
        XCTAssertEqual(result.looked, [20, 50, 100, 150, 300, 450, 600])
        XCTAssertEqual(result.landed, .some(false))
    }

    func testACursorThatCantBeReadEarlyIsReadAgain() {
        let result = check { $0 < 0.2 ? nil : 7 }
        XCTAssertEqual(result.landed, .some(true))
        XCTAssertEqual(result.after, 300)
    }

    func testOnlyTheLastLookSaysWhichFailure() {
        XCTAssertEqual(check { _ in nil }.landed, .some(nil))
        XCTAssertEqual(check { _ in nil }.looked.count, 7)
        XCTAssertEqual(check { $0 < 0.5 ? nil : 3 }.landed, .some(false))
        XCTAssertEqual(check { $0 < 0.5 ? 3 : nil }.landed, .some(nil))
    }

    func testSlowReadsSkipTheEarlyLooksTheyMissedAndGiveTheAppLonger() {
        let result = check(slow: 0.06) { _ in 0 }
        XCTAssertEqual(result.looked, [20, 100, 160, 370, 580, 790])
        XCTAssertEqual(result.landed, .some(false))
    }

    /// Without early looks this is how pastes were always checked, so it stands for the old timing.
    /// Early looks may hold up the first of the old ones by the rest of a read already under way, never more.
    func testEarlyLooksNeverLoseAPasteAndNeverDelayOneByMoreThanARead() {
        for slow in stride(from: 0, through: 0.3, by: 0.01) {
            for lands in stride(from: 0.005, through: 1.8, by: 0.01) {
                let old = check(early: [], slow: slow) { $0 < lands ? 0 : 7 }
                let new = check(slow: slow) { $0 < lands ? 0 : 7 }
                guard old.landed == .some(true) else { continue }
                XCTAssertEqual(new.landed, .some(true), "lost: lands \(lands), reads \(slow)")
                XCTAssertLessThanOrEqual(Double(new.after - old.after), slow * 1000 + 1, "late: lands \(lands), reads \(slow)")
            }
        }
    }

    func testTheOldTimingIsWhatNoEarlyLooksGives() {
        XCTAssertEqual(check(early: [], slow: 0.1) { _ in 0 }.looked, [150, 400, 650, 900])
    }

    func testATimerThatFiresEarlyAddsNoLooks() {
        XCTAssertEqual(check(timersEarly: 0.001) { _ in 0 }.looked.count, 7)
    }

    /// Returns how often it looked, the answer, and the milliseconds it took.
    private func wait(upAfter: TimeInterval) -> (looks: Int, up: Bool?, after: Int) {
        let clock = Clock(), start = clock.now
        var looks = 0
        var up: Bool?
        clock.poll.until({ looks += 1; return clock.now - start >= upAfter }, every: 0.012, for: 1) { up = $0 }
        clock.run()
        return (looks, up, Int(((clock.now - start) * 1000).rounded()))
    }

    func testKeysAlreadyUpAreNotWaitedFor() {
        let result = wait(upAfter: 0)
        XCTAssertEqual(result.looks, 1)
        XCTAssertEqual(result.up, true)
        XCTAssertEqual(result.after, 0)
    }

    func testKeysAreSeenSoonAfterTheyComeUp() {
        let result = wait(upAfter: 0.1)
        XCTAssertEqual(result.up, true)
        XCTAssertEqual(result.after, 108)
    }

    func testKeysStillHeldAreGivenUpOnAfterASecond() {
        let result = wait(upAfter: 5)
        XCTAssertEqual(result.up, false)
        XCTAssertEqual(result.after, 1008)
    }

    // Negative test 7: Short-paste bounds (counts 1–4) and zero-delta char count.
    func testShortPasteCursorSlackAndZeroDeltaCharCount() {
        XCTAssertEqual(Poll.cursorSlack(count: 1), 0)
        XCTAssertEqual(Poll.cursorSlack(count: 2), 0)
        XCTAssertEqual(Poll.cursorSlack(count: 3), 1)
        XCTAssertEqual(Poll.cursorSlack(count: 4), 2)
        XCTAssertEqual(Poll.cursorSlack(count: 20), 2)

        // count 1: 0-move must NOT confirm
        XCTAssertFalse(Poll.cursorMatches(before: 10, after: 10, count: 1))
        XCTAssertTrue(Poll.cursorMatches(before: 10, after: 11, count: 1))

        // count 2: 0-move and 1-unit move must NOT confirm
        XCTAssertFalse(Poll.cursorMatches(before: 10, after: 10, count: 2))
        XCTAssertFalse(Poll.cursorMatches(before: 10, after: 11, count: 2))
        XCTAssertTrue(Poll.cursorMatches(before: 10, after: 12, count: 2))

        // count 3: 0-move and 1-unit move must NOT confirm; 2-unit move is within slack 1
        XCTAssertFalse(Poll.cursorMatches(before: 10, after: 10, count: 3))
        XCTAssertFalse(Poll.cursorMatches(before: 10, after: 11, count: 3))
        XCTAssertTrue(Poll.cursorMatches(before: 10, after: 12, count: 3))

        // count 4: 0-move and 1-unit move must NOT confirm; 2-unit move is within slack 2
        XCTAssertFalse(Poll.cursorMatches(before: 10, after: 10, count: 4))
        XCTAssertFalse(Poll.cursorMatches(before: 10, after: 11, count: 4))
        XCTAssertTrue(Poll.cursorMatches(before: 10, after: 12, count: 4))

        // count == selectedLength -> nil (unchecked, must NOT confirm Pasted)
        XCTAssertNil(Poll.charCountMatches(before: 50, after: 50, count: 5, selectedLength: 5))
        XCTAssertEqual(Poll.charCountMatches(before: 50, after: 53, count: 5, selectedLength: 2), true)
        XCTAssertEqual(Poll.charCountMatches(before: 50, after: 50, count: 5, selectedLength: 2), false)
    }
}
