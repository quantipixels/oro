import SwiftUI
import XCTest
@testable import Oro
import class Oro.Settings  // SwiftUI has a `Settings` too

/// Windows are ordered in see-through, so nothing shows on the screen they run on.
@MainActor
final class WindowsTests: XCTestCase {
    private let windows = Windows()

    override func setUp() async throws {
        _ = NSApplication.shared
    }

    private func open<V: View>(_ title: String, closed: @escaping () -> Void = {}, _ view: () -> V) async throws -> NSWindow {
        let window = windows.window(title, closed: closed, view)
        window.alphaValue = 0
        window.orderFront(nil)
        try await settle()
        return window
    }

    private func settings(_ settings: Settings) -> SettingsView {
        let session = SettingsSession(settings: settings, test: LevelTest(), news: DeviceNews { _ in },
                                      permissionsShown: { _ in }, allAllowed: { true })
        return SettingsView(updater: Updater(), permissions: Permissions(), session: session)
    }

    private func history() -> History {
        History(file: FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID())/history.json"))
    }

    func testAnOpenWindowIsReused() async throws {
        let first = try await open("A") { Text("a") }
        XCTAssertIdentical(windows.window("A") { Text("a") }, first)
        first.close()
    }

    func testAClosedWindowAndItsViewAreFreed() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WindowsTests"))
        defer { defaults.removePersistentDomain(forName: "WindowsTests") }
        weak var window: NSWindow?
        weak var controller: NSViewController?
        weak var shown: History?
        for round in 0..<2 {
            do {
                let history = history()
                shown = history
                let historyWindow = try await open("History") { HistoryView(model: HistoryModel(history: history)) }
                window = historyWindow
                controller = historyWindow.contentViewController
                historyWindow.performClose(nil)
            }
            try await settle { window == nil && controller == nil && shown == nil }
            XCTAssertNil(window, "round \(round)")
            XCTAssertNil(controller, "round \(round)")
            XCTAssertNil(shown, "round \(round)")

            do {
                let settingsWindow = try await open("Settings") { settings(Settings(defaults: defaults, saving: false)) }
                window = settingsWindow
                controller = settingsWindow.contentViewController
                settingsWindow.performClose(nil)
            }
            try await settle { window == nil && controller == nil }
            XCTAssertNil(window, "round \(round)")
            XCTAssertNil(controller, "round \(round)")
        }
    }

    func testAWindowIsStillThereWhileItCloses() async throws {
        weak var window: NSWindow?
        autoreleasepool {
            let made = windows.window("A") { Text("a") }
            window = made
            made.close()
        }
        XCTAssertNotNil(window)
        try await settle { window == nil }
        XCTAssertNil(window)
    }

    func testClosingAnOldWindowAgainLeavesItsReplacementAlone() async throws {
        var closed = 0
        let old = try await open("A") { Text("old") }
        old.close()
        let new = try await open("A", closed: { closed += 1 }) { Text("new") }
        // AppKit sends no second notice on its own, so one is handed over.
        windows.windowWillClose(Notification(name: NSWindow.willCloseNotification, object: old))
        XCTAssertEqual(closed, 0)
        XCTAssertIdentical(windows.window("A") { Text("a") }, new)
        new.close()
    }

    func testClosingRunsItsActionOnceAndOnlyForThatWindow() async throws {
        var closed: [String] = []
        let a = try await open("A", closed: { closed.append("A") }) { Text("a") }
        let b = try await open("B", closed: { closed.append("B") }) { Text("b") }
        a.close()
        a.close()
        XCTAssertEqual(closed, ["A"])
        b.close()
        XCTAssertEqual(closed, ["A", "B"])
    }

    func testAWindowOpensAgainWhereItWasAtTheSameSize() async throws {
        let first = try await open("History") { HistoryView(model: HistoryModel(history: history())) }
        var frame = first.frame
        frame.origin.x -= 90
        frame.origin.y -= 40
        frame.size.width += 60
        frame.size.height += 30
        first.setFrame(frame, display: true)
        try await settle()
        frame = first.frame
        first.close()
        try await settle()
        let second = try await open("History") { HistoryView(model: HistoryModel(history: history())) }
        XCTAssertEqual(second.frame, frame)
        second.close()
    }

    /// Settings is one size, whatever the page, which may change while it is closed.
    func testSettingsOpensAgainWhereItWasAtThePageAskedFor() async throws {
        let defaults = try XCTUnwrap(UserDefaults(suiteName: "WindowsTests"))
        defer { defaults.removePersistentDomain(forName: "WindowsTests") }
        let saved = Settings(defaults: defaults, saving: false)
        saved.page = .model
        let first = windows.window("Settings", dress: SettingsView.dress) { settings(saved) }
        first.alphaValue = 0
        first.orderFront(nil)
        try await settle { first.frame.size == Design.Prefs.window }
        XCTAssertEqual(first.frame.size, Design.Prefs.window)
        first.setFrameTopLeftPoint(NSPoint(x: first.frame.minX - 70, y: first.frame.maxY - 20))
        let frame = first.frame
        first.close()
        try await settle()
        saved.page = .about
        let second = windows.window("Settings", dress: SettingsView.dress) { settings(saved) }
        second.alphaValue = 0
        second.orderFront(nil)
        try await settle()
        XCTAssertEqual(second.frame, frame)
        second.close()
    }

    func testAWindowLeftOffEveryScreenOpensInTheMiddle() async throws {
        let first = windows.window("A") { Text("a").frame(width: 300, height: 200) }
        let middle = first.frame
        first.setFrameOrigin(NSPoint(x: -20_000, y: -20_000))
        first.close()
        try await settle()
        let second = windows.window("A") { Text("a").frame(width: 300, height: 200) }
        XCTAssertEqual(second.frame, middle)
        second.close()
    }

    /// History's window asks for its toolbar; Settings' is made as it was.
    func testAWindowThatAsksForNoToolbarIsLeftAsItWas() {
        let windows = Windows()
        let window = windows.window("Plain") { Text("a") }
        let host = window.contentViewController as? NSHostingController<Text>
        // A window changes its controller's default, so the one compared with is in a window too.
        let untouched = NSHostingController(rootView: Text("a"))
        let other = NSWindow(contentViewController: untouched)
        other.isReleasedWhenClosed = false
        XCTAssertEqual(host?.sceneBridgingOptions.rawValue, untouched.sceneBridgingOptions.rawValue)
        XCTAssertTrue(window.styleMask.contains(.fullSizeContentView))
        XCTAssertNil(window.toolbar)
        window.close()
    }
}
