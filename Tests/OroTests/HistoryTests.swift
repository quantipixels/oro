import XCTest
@testable import Oro

/// A history file that can't be read is never written over, Clear All leaves no dictated text behind,
/// and the window is told when History can't be saved or cleared.
final class HistoryTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oro-history-\(UUID().uuidString)")
    private var file: URL { folder.appendingPathComponent("history.json") }

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try setFolder(writable: true)
        for name in try names() { try lock(name, false) }
        try FileManager.default.removeItem(at: folder)
    }

    private func setFolder(writable: Bool) throws {
        try FileManager.default.setAttributes([.posixPermissions: writable ? 0o700 : 0o500], ofItemAtPath: folder.path)
    }

    private func lock(_ name: String, _ locked: Bool) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: folder.appendingPathComponent(name).path)
    }

    private func names() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
    }

    /// Waits for queued saves and for what they report to the window.
    private func settle(_ history: History) {
        history.flush()
        let reported = expectation(description: "reported")
        DispatchQueue.main.async { reported.fulfill() }
        wait(for: [reported], timeout: 5)
    }

    /// Opens History while the folder is read-only, so a bad file can't be moved aside.
    private func openStuck(_ text: String) throws -> History {
        try write(text)
        try setFolder(writable: false)
        let history = History(file: file)
        try setFolder(writable: true)
        return history
    }

    private func write(_ text: String) throws {
        try Data(text.utf8).write(to: file)
    }

    private func dictate(_ text: String) {
        let history = History(file: file)
        history.add(text)
        history.flush()
    }

    /// The text of every file in the folder.
    private func contents() throws -> [String] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map {
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: $0.path)
            return try String(contentsOf: $0, encoding: .utf8)
        }
    }

    func testSavedDictationsAreReadBack() {
        dictate("one")
        XCTAssertEqual(History(file: file).entries.map(\.text), ["one"])
    }

    func testUndecodableFileIsKeptAside() throws {
        try write("not history")
        dictate("new")
        XCTAssertEqual(History(file: file).entries.map(\.text), ["new"])
        XCTAssertTrue(try contents().contains("not history"))
    }

    func testUnreadableFileIsKeptAside() throws {
        try write("locked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        dictate("new")
        XCTAssertTrue(try contents().contains("locked"))
    }

    func testASecondBadFileDoesNotOverwriteTheFirst() throws {
        try write("first")
        dictate("new")
        try write("second")
        dictate("newer")
        let kept = try contents()
        XCTAssertTrue(kept.contains("first"))
        XCTAssertTrue(kept.contains("second"))
    }

    func testFileThatCannotBeMovedIsNotSavedOver() throws {
        try write("stuck")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        let history = History(file: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        history.add("new")
        history.flush()
        XCTAssertEqual(try contents(), ["stuck"])
        XCTAssertEqual(history.entries.map(\.text), ["new"])
    }

    func testClearAllDeletesOnlyWhatOroMade() throws {
        for text in ["first", "second"] {
            try write(text)
            _ = History(file: file)
        }
        let others = ["history-unreadable-0.json", "history-unreadable-01.json", "history-unreadable-+1.json",
                      "history-unreadable-.json", "history-unreadable-1.txt", "history-unreadable-1.json.bak",
                      "old-history-unreadable-1.json", "history.json.bak", "notes.json"]
        for name in others { try Data("mine".utf8).write(to: folder.appendingPathComponent(name)) }
        let history = try openStuck("third")
        history.clear()
        settle(history)
        XCTAssertEqual(try names(), (others + ["history.json"]).sorted())
        XCTAssertNil(history.problem)
        XCTAssertEqual(History(file: file).entries.map(\.text), [])
        dictate("next")
        XCTAssertEqual(History(file: file).entries.map(\.text), ["next"])
    }

    func testClearAllIsOfferedWhileOnlyKeptAsideTextRemains() throws {
        try write("old")
        _ = History(file: file)
        let history = History(file: file)
        XCTAssertEqual(history.entries.map(\.text), [])
        XCTAssertTrue(history.canClear)
        history.clear()
        settle(history)
        XCTAssertFalse(history.canClear)
        XCTAssertFalse(History(file: file).canClear)
    }

    func testASaveQueuedBeforeClearAllNeverWritesTheOldTextBack() throws {
        let history = History(file: file)
        history.add(String(repeating: "secret ", count: 2_000_000))
        history.clear()
        settle(history)
        XCTAssertFalse(try contents().contains { $0.contains("secret") })
    }

    func testAFailedSaveIsShownUntilSavingWorks() throws {
        let history = History(file: file)
        try setFolder(writable: false)
        history.add("one")
        settle(history)
        XCTAssertEqual(history.problem, .notSaved)
        try setFolder(writable: true)
        history.add("two")
        settle(history)
        XCTAssertNil(history.problem)
    }

    func testAClearThatFailsIsShownUntilTheOldTextIsGone() throws {
        dictate("old")
        let history = History(file: file)
        try setFolder(writable: false)
        history.clear()
        settle(history)
        XCTAssertEqual(history.problem, .notDeleted)
        XCTAssertTrue(history.canClear)
        try setFolder(writable: true)
        history.add("new")
        settle(history)
        XCTAssertNil(history.problem)
        XCTAssertFalse(try contents().contains { $0.contains("old") })
    }

    func testAFileThatCannotBeMovedIsShownUntilClearAllWorks() throws {
        let history = try openStuck("stuck")
        XCTAssertEqual(history.problem, .blocked)
        XCTAssertTrue(history.canClear)
        try setFolder(writable: false)
        history.clear()
        settle(history)
        XCTAssertEqual(history.problem, .notDeleted)
        try setFolder(writable: true)
        history.clear()
        history.add("new")
        settle(history)
        XCTAssertNil(history.problem)
        XCTAssertEqual(History(file: file).entries.map(\.text), ["new"])
    }

    func testACopyThatCannotBeDeletedIsShownUntilClearAllWorks() throws {
        try write("old")
        let history = History(file: file)
        try lock("history-unreadable-1.json", true)
        history.clear()
        history.add("new")
        settle(history)
        XCTAssertEqual(history.problem, .notDeleted)
        XCTAssertTrue(history.canClear)
        try lock("history-unreadable-1.json", false)
        history.clear()
        settle(history)
        XCTAssertNil(history.problem)
        XCTAssertEqual(try names(), ["history.json"])
    }

    func testClearAllNeverDeletesAFolder() throws {
        let inside = folder.appendingPathComponent("history-unreadable-1.json/keep.txt")
        try FileManager.default.createDirectory(at: inside.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("mine".utf8).write(to: inside)
        let history = History(file: file)
        history.clear()
        settle(history)
        XCTAssertTrue(FileManager.default.fileExists(atPath: inside.path))
        XCTAssertEqual(history.problem, .notDeleted)
    }
}
