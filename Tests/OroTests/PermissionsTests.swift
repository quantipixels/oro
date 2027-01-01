import XCTest
@testable import Oro

final class PermissionsTests: XCTestCase {
    func testStateFollowsTheThreeSignals() {
        XCTAssertEqual(AccessibilityState.of(trusted: true, hotkeyRunning: true, postEventAccess: true), .working)
        XCTAssertEqual(AccessibilityState.of(trusted: true, hotkeyRunning: true, postEventAccess: false), .trustedButCantPost)
        XCTAssertEqual(AccessibilityState.of(trusted: true, hotkeyRunning: false, postEventAccess: true), .allowedButHotkeyOff)
        XCTAssertEqual(AccessibilityState.of(trusted: false, hotkeyRunning: false, postEventAccess: false), .notAllowed)
        XCTAssertEqual(AccessibilityState.of(trusted: false, hotkeyRunning: true, postEventAccess: true), .notAllowed)
    }

    func testAllAllowedNeedsAWorkingHotkey() {
        XCTAssertTrue(Permissions.allAllowed(micAllowed: true, accessibility: .working))
        XCTAssertFalse(Permissions.allAllowed(micAllowed: true, accessibility: .allowedButHotkeyOff))
        XCTAssertFalse(Permissions.allAllowed(micAllowed: true, accessibility: .trustedButCantPost))
        XCTAssertFalse(Permissions.allAllowed(micAllowed: true, accessibility: .notAllowed))
        XCTAssertFalse(Permissions.allAllowed(micAllowed: false, accessibility: .working))
    }

    func testFixClearsTheOldEntryThenAsksThenOpensTheList() {
        XCTAssertEqual(AccessibilityFix.plan, [.resetEntry, .prompt, .openList])
    }

    func testOnlyDisagreementsAreWorthALogLine() {
        XCTAssertNil(AccessibilityState.disagreement(trusted: true, hotkeyRunning: true))
        XCTAssertNil(AccessibilityState.disagreement(trusted: false, hotkeyRunning: false))
        XCTAssertNotNil(AccessibilityState.disagreement(trusted: true, hotkeyRunning: false))
        XCTAssertNotNil(AccessibilityState.disagreement(trusted: true, hotkeyRunning: true, postEventAccess: false))
        XCTAssertNotNil(AccessibilityState.disagreement(trusted: false, hotkeyRunning: true))
    }

    func testResetRunsOffMainThreadAndPublishesFailureNotice() {
        let permissions = Permissions()
        var ranOffMain = false
        permissions.runReset = { service, _ in
            ranOffMain = !Thread.isMainThread
            return Permissions.ResetResult(succeeded: false, message: "Could not reset \(service): denied")
        }
        let done = expectation(description: "reset finished")
        permissions.reset("Accessibility") {
            XCTAssertTrue(Thread.isMainThread)
            done.fulfill()
        }
        wait(for: [done], timeout: 2)
        XCTAssertTrue(ranOffMain)
        XCTAssertEqual(permissions.resetNotice, "Could not reset Accessibility: denied")
    }

    func testPollingRunsOnlyWhileSettingsVisibleOrPermissionMissing() {
        XCTAssertNil(Permissions.pollingInterval(allAllowed: true, settingsVisible: false))
        XCTAssertEqual(Permissions.pollingInterval(allAllowed: true, settingsVisible: true), 1)
        XCTAssertEqual(Permissions.pollingInterval(allAllowed: false, settingsVisible: false), 1)
        XCTAssertEqual(Permissions.pollingInterval(allAllowed: false, settingsVisible: true), 1)
    }

    func testSettingsVisibilityControlsPollingTimer() {
        let permissions = Permissions()
        permissions.setSettingsVisible(true)
        XCTAssertTrue(permissions.isPolling)
        permissions.setSettingsVisible(false)
        XCTAssertEqual(permissions.isPolling, !permissions.allAllowed)
    }
}
