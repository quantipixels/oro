import ApplicationServices
import XCTest
@testable import Oro

/// An app that answers from a table and counts what it is asked.
private final class FakeApp {
    var attributes: [AXUIElement: [String: CFTypeRef]] = [:]
    var movable = false
    var togetherFails = false
    var missing: CFTypeRef = {
        var error = AXError.noValue
        return AXValueCreate(.axError, &error)!
    }()
    private(set) var calls = 0

    var ask: Focus.Ask {
        Focus.Ask(together: { element, names in
            self.calls += 1
            return self.togetherFails ? nil : names.map { self.attributes[element]?[$0] ?? self.missing }
        }, one: { element, name in
            self.calls += 1
            return self.attributes[element]?[name]
        }, settable: { _, _ in
            self.calls += 1
            return self.movable
        })
    }
}

final class FocusTests: XCTestCase {
    private let fake = FakeApp()
    // Stand-ins that are never messaged: each is only a key in the fake's table.
    private let field = AXUIElementCreateApplication(90_001)
    private let group = AXUIElementCreateApplication(90_002)
    private let area = AXUIElementCreateApplication(90_003)
    private let window = AXUIElementCreateApplication(90_004)

    private func point(_ type: AXValueType) -> AXValue {
        var point = CGPoint(x: 1, y: 2), size = CGSize(width: 30, height: 4)
        return type == .cgPoint ? AXValueCreate(type, &point)! : AXValueCreate(type, &size)!
    }

    private func set(_ element: AXUIElement, _ role: String, parent: AXUIElement? = nil) {
        fake.attributes[element] = [kAXRoleAttribute: role as CFString]
        fake.attributes[element]?[kAXParentAttribute] = parent
    }

    private func textField(in parent: AXUIElement) {
        set(field, kAXTextFieldRole, parent: parent)
        fake.attributes[field]?[kAXPositionAttribute] = point(.cgPoint)
        fake.attributes[field]?[kAXSizeAttribute] = point(.cgSize)
        fake.attributes[field]?[kAXWindowAttribute] = window
        fake.attributes[window] = [kAXTitleAttribute: "Note" as CFString]
    }

    private func read() -> Focus { Focus.box(field, app: 7, ask: fake.ask) }

    func testANativeFieldIsReadInThreeCalls() {
        textField(in: window)
        set(window, kAXWindowRole)
        fake.attributes[window]?[kAXTitleAttribute] = "Note" as CFString
        let box = read()
        XCTAssertTrue(box.editable)
        XCTAssertTrue(box.native)
        XCTAssertFalse(box.secure)
        XCTAssertEqual(box.place, "AXTextField@1.0,2.0,30.0x4.0")
        XCTAssertEqual(box.title, "Note")
        XCTAssertTrue(box.window.map { CFEqual($0, window) } == true)
        XCTAssertEqual(fake.calls, 3)  // the box, its parent, the window's title
    }

    func testAWebFieldIsReadInFourCalls() {
        textField(in: group)
        set(group, kAXGroupRole, parent: area)
        set(area, "AXWebArea", parent: window)
        let box = read()
        XCTAssertTrue(box.editable)
        XCTAssertFalse(box.native)
        XCTAssertEqual(fake.calls, 4)  // the box, two parents, the window's title
    }

    /// Each missing value arrives as an error, or as null, in its place.
    func testMissingAttributesBehaveAsMissing() {
        for missing in [fake.missing, kCFNull as CFTypeRef] {
            fake.missing = missing
            set(field, kAXTextFieldRole)
            let box = read()
            XCTAssertTrue(box.editable, "enabled unless it says otherwise")
            XCTAssertNil(box.place)
            XCTAssertNil(box.window)
            XCTAssertNil(box.title)
            XCTAssertFalse(box.secure)
        }
    }

    func testDisabledSecureAndProtectedBoxesAreTold() {
        set(field, kAXTextFieldRole)
        fake.attributes[field]?[kAXEnabledAttribute] = kCFBooleanFalse
        XCTAssertFalse(read().editable)
        set(field, kAXTextFieldRole)
        fake.attributes[field]?[kAXSubroleAttribute] = kAXSecureTextFieldSubrole as CFString
        XCTAssertTrue(read().secure)
        set(field, kAXTextFieldRole)
        fake.attributes[field]?["AXProtectedContent"] = kCFBooleanTrue
        XCTAssertTrue(read().secure)
    }

    func testAnotherRoleIsEditableWhenItsCursorMoves() {
        set(field, kAXGroupRole)
        XCTAssertFalse(read().editable)
        fake.movable = true
        XCTAssertTrue(read().editable)
    }

    func testWhenTheOneCallFailsEachAttributeIsAskedFor() {
        textField(in: window)
        set(window, kAXWindowRole)
        fake.togetherFails = true
        let box = read()
        XCTAssertTrue(box.editable)
        XCTAssertTrue(box.native)
        XCTAssertNotNil(box.place)
    }

    func testAnAppIsAskedOnceUnlessItsAnswerCouldChange() {
        for (answer, final) in [(AXError.success, true), (.attributeUnsupported, true), (.cannotComplete, false),
                                (.notImplemented, false), (.apiDisabled, false), (.failure, false)] {
            var answered = Focus.Answered()
            answered.record(5, started: 100, answer)
            XCTAssertEqual(answered.contains(5, started: 100), final, "\(answer.rawValue)")
        }
    }

    func testANewAppWithAnOldProcessIdIsAsked() {
        var answered = Focus.Answered()
        answered.record(5, started: 100, .success)
        XCTAssertFalse(answered.contains(5, started: 101))
        XCTAssertFalse(answered.contains(5, started: nil))
        answered.record(6, started: nil, .success)
        XCTAssertFalse(answered.contains(6, started: nil))
    }

    func testAProcessHasAStartTime() {
        let mine = Focus.startTime(of: getpid())
        XCTAssertNotNil(mine)
        XCTAssertEqual(mine, Focus.startTime(of: getpid()))
        XCTAssertNotEqual(mine, Focus.startTime(of: 1))
        XCTAssertNil(Focus.startTime(of: 99_999_999))
    }
}
