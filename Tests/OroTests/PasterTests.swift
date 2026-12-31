import ApplicationServices
import XCTest
@testable import Oro

final class PasterTests: XCTestCase {
    private func box(secure: Bool) -> Focus {
        let app = getpid()
        return Focus(element: AXUIElementCreateApplication(app), app: app, editable: true, secure: secure,
                     native: true, place: nil, window: nil, title: nil)
    }

    func testABoxThatIsNowAPasswordFieldIsRefused() {
        let target = box(secure: false)
        XCTAssertNil(Paster.refusal(of: box(secure: false), for: target))
        XCTAssertEqual(Paster.refusal(of: box(secure: true), for: target), "Password field")
        XCTAssertEqual(Paster.refusal(of: nil, for: target), "Focus moved")
    }
}
