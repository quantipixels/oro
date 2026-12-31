import XCTest
@testable import Oro
import OroCore

final class PendingPasteTests: XCTestCase {
    private var time = Date(timeIntervalSince1970: 1_000)
    private let noField = Paster.Outcome.kept("No text field · text is on the clipboard")

    private func make() -> PendingPaste { PendingPaste(window: 15, now: { self.time }) }

    func testStartsOnlyForNoTextField() {
        var pending = make()
        XCTAssertFalse(pending.begin("a", after: .pasted, enabled: true))
        XCTAssertFalse(pending.begin("a", after: .sent("No text field"), enabled: true))
        XCTAssertFalse(pending.begin("a", after: .kept("Password field · text is on the clipboard"), enabled: true))
        XCTAssertFalse(pending.begin("a", after: .kept("Focus moved · text is on the clipboard"), enabled: true))
        XCTAssertFalse(pending.begin("a", after: .kept("Paste needs Accessibility · text is on the clipboard"), enabled: true))
        XCTAssertFalse(pending.isWaiting)
        XCTAssertTrue(pending.begin("a", after: noField, enabled: true))
        XCTAssertTrue(pending.isWaiting)
    }

    func testOffNeverStarts() {
        var pending = make()
        XCTAssertFalse(pending.begin("a", after: noField, enabled: false))
        XCTAssertFalse(pending.isWaiting)
    }

    func testExpiresAfterFifteenSeconds() {
        var pending = make()
        _ = pending.begin("a", after: noField, enabled: true)
        time += 14.9
        XCTAssertTrue(pending.isWaiting)
        XCTAssertFalse(pending.expire())
        time += 0.2
        XCTAssertFalse(pending.isWaiting)
        XCTAssertNil(pending.clicked(editable: true, secure: false, ours: false))
        XCTAssertTrue(pending.expire())
        XCTAssertFalse(pending.expire())
    }

    func testSecondTakeReplacesTheFirstAndRestartsTheWindow() {
        var pending = make()
        _ = pending.begin("first", after: noField, enabled: true)
        time += 10
        _ = pending.begin("second", after: noField, enabled: true)
        time += 10
        XCTAssertEqual(pending.clicked(editable: true, secure: false, ours: false), "second")
    }

    func testEscapeCancelsAndOnlyWhenWaiting() {
        var pending = make()
        XCTAssertFalse(pending.stop())  // Escape then reaches the focused app
        _ = pending.begin("a", after: noField, enabled: true)
        XCTAssertTrue(pending.stop())
        XCTAssertFalse(pending.isWaiting)
        XCTAssertNil(pending.clicked(editable: true, secure: false, ours: false))
    }

    func testUnsuitableClicksKeepWaiting() {
        var pending = make()
        _ = pending.begin("a", after: noField, enabled: true)
        XCTAssertNil(pending.clicked(editable: false, secure: false, ours: false))
        XCTAssertNil(pending.clicked(editable: true, secure: true, ours: false))
        XCTAssertNil(pending.clicked(editable: true, secure: false, ours: true))
        XCTAssertTrue(pending.isWaiting)
    }

    func testPastingClearsTheWait() {
        var pending = make()
        _ = pending.begin("a", after: noField, enabled: true)
        XCTAssertEqual(pending.clicked(editable: true, secure: false, ours: false), "a")
        XCTAssertFalse(pending.isWaiting)
        XCTAssertNil(pending.clicked(editable: true, secure: false, ours: false))
    }
}
