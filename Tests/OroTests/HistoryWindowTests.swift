import AppKit
import Combine
import XCTest
@testable import Oro

/// The History window's days, selection, undo, Paste Again and keys. Dictations are made up,
/// in a folder of their own, and nothing reaches the clipboard.
@MainActor
final class HistoryWindowTests: XCTestCase {
    private let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oro-window-\(UUID().uuidString)")
    private var file: URL { folder.appendingPathComponent("history.json") }
    private var copied: [String] = []
    private var now = Date()

    override func setUp() async throws {
        _ = NSApplication.shared
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private var made: [History] = []

    override func tearDown() async throws {
        made.forEach { $0.flush() }  // no save may be writing as the folder goes
        try FileManager.default.removeItem(at: folder)
    }

    private final class App: FrontApp {
        let processIdentifier: pid_t
        var isTerminated = false
        init(_ pid: pid_t) { processIdentifier = pid }
    }

    private func history(_ texts: [String] = []) -> History {
        let history = History(file: file)
        for text in texts.reversed() { history.add(text) }
        made.append(history)
        return history
    }

    private func model(_ history: History) -> HistoryModel {
        HistoryModel(history: history, clock: { self.now }, copyText: { self.copied.append($0) })
    }

    private func id(_ text: String, _ model: HistoryModel) -> UUID? {
        model.history.entries.first { $0.text == text }?.id
    }

    private func onDisk(_ history: History) -> [String] {
        history.flush()
        return History(file: file).entries.map(\.text)
    }

    private func allText() throws -> String {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .map { try String(contentsOf: $0, encoding: .utf8) }.joined()
    }

    // MARK: Days

    private func calendar(_ identifier: Calendar.Identifier = .gregorian) -> Calendar {
        var calendar = Calendar(identifier: identifier)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar().date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    private func titles(_ dates: [Date], now: Date, calendar: Calendar? = nil, locale: String = "en_GB") -> [String] {
        historyDays(dates.map { HistoryEntry(text: "a", date: $0) }, now: now,
                    calendar: calendar ?? self.calendar(), locale: Locale(identifier: locale)).map(\.title)
    }

    func testDaysAreNamedFromToday() {
        let dates = [date(2025, 12, 24, 9), date(2025, 12, 24, 0), date(2025, 12, 23, 23), date(2025, 12, 22)]
        XCTAssertEqual(titles(dates, now: date(2025, 12, 24, 10)), ["Today", "Yesterday", "Monday 22 December"])
        XCTAssertEqual(historyDays(dates.map { HistoryEntry(text: "a", date: $0) }, now: date(2025, 12, 24),
                                   calendar: calendar()).map(\.entries.count), [2, 1, 1])
        XCTAssertEqual(titles([], now: now), [])
    }

    func testTheYearIsSaidOnlyWhenItIsNotThisOne() {
        let dates = [date(2025, 12, 31, 23), date(2025, 12, 30)]
        XCTAssertEqual(titles(dates, now: date(2026, 1, 1, 0)), ["Yesterday", "Tuesday, 30 December 2025"])
        XCTAssertEqual(titles([date(2025, 12, 22)], now: date(2025, 12, 31)), ["Monday 22 December"])
    }

    func testDaysFollowThePersonsCalendarAndLanguage() {
        let dates = [date(2025, 12, 22)]
        XCTAssertEqual(titles(dates, now: date(2025, 12, 31), locale: "fr_FR"), ["lundi 22 décembre"])
        // A Hebrew year turns in September, so 1 September is last year's by 1 December.
        let hebrew = titles([date(2025, 9, 1)], now: date(2025, 12, 1), calendar: calendar(.hebrew))[0]
        XCTAssertTrue(hebrew.contains("5785"), hebrew)
        XCTAssertFalse(titles([date(2025, 9, 1)], now: date(2025, 12, 1))[0].contains("2025"))
    }

    func testHeadingsMoveOnAtMidnight() async throws {
        now = date(2025, 12, 24, 23)
        let history = history()
        let model = model(history)
        history.add("a")
        now = Date()
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        try await settle { model.days.map(\.title) == ["Today"] }
        XCTAssertEqual(model.days.map(\.title), ["Today"])
        now = Calendar.current.date(byAdding: .day, value: 1, to: now)!
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        try await settle { model.days.map(\.title) == ["Yesterday"] }
        XCTAssertEqual(model.days.map(\.title), ["Yesterday"])
    }

    // MARK: Selection, delete and undo

    func testTheSelectionStaysOnItsDictationWhenOneArrives() {
        let history = history(["a", "b"])
        let model = model(history)
        model.selection = id("b", model)
        history.add("new")
        XCTAssertEqual(model.selected?.text, "b")
        XCTAssertEqual(model.rows.map(\.text), ["new", "a", "b"])
    }

    func testASearchShowsItsMatchesAndDropsAHiddenSelection() {
        let history = history(["apple", "pear"])
        let model = model(history)
        model.selection = id("pear", model)
        history.search = "PEA"
        XCTAssertEqual(model.rows.map(\.text), ["pear"])
        XCTAssertEqual(model.selected?.text, "pear")
        history.search = "apple"
        XCTAssertNil(model.selection)
        history.search = "zebra"
        XCTAssertTrue(model.days.isEmpty)
    }

    func testDeleteMovesTheSelectionOnAndToTheOneBeforeAtTheEnd() {
        let model = model(history(["a", "b", "c"]))
        model.selection = id("b", model)
        model.delete(model.selection)
        XCTAssertEqual(model.selected?.text, "c")
        model.delete(model.selection)
        XCTAssertEqual(model.selected?.text, "a")
        model.delete(model.selection)
        XCTAssertNil(model.selection)
    }

    func testDeletingAnotherRowLeavesTheSelection() {
        let model = model(history(["a", "b"]))
        model.selection = id("a", model)
        model.delete(id("b", model))
        XCTAssertEqual(model.selected?.text, "a")
    }

    func testUndoPutsADictationBackAtItsPlaceAndInTheFile() {
        let history = history(["a", "b", "c", "d"])
        let model = model(history)
        model.undo.groupsByEvent = false
        model.delete(id("b", model))
        model.delete(id("c", model))
        model.delete(id("d", model))
        history.add("new")
        model.undo.undo()
        XCTAssertEqual(history.entries.map(\.text), ["new", "a", "d"])
        model.undo.undo()
        model.undo.undo()
        XCTAssertEqual(history.entries.map(\.text), ["new", "a", "b", "c", "d"])
        XCTAssertEqual(model.selected?.text, "b")
        XCTAssertEqual(onDisk(history), ["new", "a", "b", "c", "d"])
    }

    func testClearAllEndsUndoAndLeavesNoTextOnDisk() throws {
        let history = history(["secret", "other"])
        let model = model(history)
        model.delete(id("secret", model))
        model.clearAll()
        XCTAssertEqual(model.undo.canUndo, false)
        model.undo.undo()
        history.flush()
        XCTAssertEqual(history.entries.count, 0)
        XCTAssertFalse(try allText().contains("secret"))
        XCTAssertFalse(try allText().contains("other"))
    }

    func testClosingEndsUndo() {
        let model = model(history(["a"]))
        model.delete(id("a", model))
        XCTAssertEqual(model.undo.canUndo, true)
        model.close()
        XCTAssertEqual(model.undo.canUndo, false)
    }

    // MARK: Copy and Paste Again

    func testCopyShowsItsTickForAWhile() async throws {
        let model = model(history(["a"]))
        model.copy(nil)
        XCTAssertFalse(model.copied)
        model.copy(id("a", model))
        XCTAssertEqual(copied, ["a"])
        XCTAssertTrue(model.copied)
        try await settle(.seconds(Design.Motion.pasted + 3)) { !model.copied }
        XCTAssertFalse(model.copied)
    }

    func testPasteAgainGoesBackToTheLastAppThatIsNotOro() {
        let model = model(history(["a"]))
        let activations = PassthroughSubject<FrontApp, Never>()
        let editor = App(2), mail = App(3), oro = App(1)
        var pasted: [(String, pid_t?)] = []
        model.paste = { pasted.append(($0, $1?.processIdentifier)) }
        model.follow([oro, editor], then: activations.eraseToAnyPublisher(), own: 1)
        model.pasteAgain(id("a", model))
        activations.send(mail)
        activations.send(oro)
        model.pasteAgain(id("a", model))
        mail.isTerminated = true
        model.pasteAgain(id("a", model))
        XCTAssertEqual(pasted.map(\.1), [2, 3, nil])
        XCTAssertEqual(pasted.map(\.0), ["a", "a", "a"])
        model.close()
        activations.send(editor)
        XCTAssertNil(model.back, "no longer watching")
    }

    /// Cairo's clocks go forward at midnight on 24 April 2026, so that day starts at 1 o'clock.
    func testDaysAreCalendarDaysWhereClocksGoForwardAtMidnight() throws {
        var cairo = calendar()
        cairo.timeZone = TimeZone(identifier: "Africa/Cairo")!
        func noon(_ day: Int) -> Date { cairo.date(from: DateComponents(year: 2026, month: 4, day: day, hour: 12))! }
        let entries = [25, 24, 23].map { HistoryEntry(text: "\($0)", date: noon($0)) }
        let titles = historyDays(entries, now: noon(25), calendar: cairo, locale: Locale(identifier: "en_GB")).map(\.title)
        XCTAssertEqual(Array(titles.prefix(2)), ["Today", "Yesterday"])
        XCTAssertEqual(Set(titles).count, 3, "\(titles)")
        XCTAssertEqual(ageLabel(noon(24), now: noon(25), calendar: cairo), "Yesterday")
    }

    // MARK: After a restart

    func testAKeptCopyAfterARestartSaysNothingAndCanStillBeCleared() throws {
        try Data("old".utf8).write(to: Config.Paths.unreadable(file, copy: 1))
        let history = history()
        XCTAssertNil(history.problem)
        XCTAssertTrue(history.canClear)
    }

    func testClearAllGoesOffOnceASaveFindsTheCopiesGone() async throws {
        let copy = Config.Paths.unreadable(file, copy: 1)
        try Data("old".utf8).write(to: copy)
        let history = history()
        try FileManager.default.removeItem(at: copy)
        history.add("a")
        history.remove(history.entries[0])
        history.flush()
        try await settle { !history.canClear }
        XCTAssertFalse(history.canClear)
    }

    // MARK: The window

    private func open(_ history: History, paste: @escaping (String, FrontApp?) -> Void = { _, _ in }) async throws
        -> (NSWindow, HistoryModel, Windows) {
        let windows = Windows()
        var made: HistoryModel?
        let window = windows.history(history, model: { _ in
            made = self.model(history)
            return made!
        }, paste: paste)
        window.alphaValue = 0
        window.orderFront(nil)
        try await settle { window.firstResponder is NSTableView }  // the list takes the keys as it appears
        return (window, made!, windows)
    }

    private func key(_ characters: String, _ code: UInt16, command: Bool = false, in window: NSWindow) -> NSEvent {
        let arrow: NSEvent.ModifierFlags = code == 125 || code == 126 ? [.function, .numericPad] : []
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: command ? .command : arrow, timestamp: 0,
                         windowNumber: window.windowNumber, context: nil, characters: characters,
                         charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)!
    }

    private func perform(_ action: String, in window: NSWindow) {
        XCTAssertEqual(window.firstResponder?.tryToPerform(Selector((action)), with: nil), true, action)
    }

    func testTheListTakesCopyDeleteUndoAndFind() async throws {
        let history = history(["a", "b"])
        let (window, model, _) = try await open(history)
        XCTAssertEqual(window.title, "History")
        XCTAssertEqual(window.frame.width, Design.Size.history.width)
        let table = try XCTUnwrap(find(NSTableView.self, in: XCTUnwrap(window.contentView)))
        // The table has a row for each day's heading too.
        func shows(_ rows: Int, selected: Int) -> Bool {
            table.numberOfRows == rows && table.selectedRowIndexes == [selected]
        }
        model.selection = id("a", model)
        try await settle { shows(3, selected: 1) }
        perform("copy:", in: window)
        XCTAssertEqual(copied, ["a"])
        window.sendEvent(key("\u{7F}", 51, in: window))
        try await settle { shows(2, selected: 1) }
        XCTAssertEqual(history.entries.map(\.text), ["b"])
        perform("undo:", in: window)
        XCTAssertEqual(history.entries.map(\.text), ["a", "b"])
        try await settle { shows(3, selected: 1) }
        window.sendEvent(key("\u{F701}", 125, in: window))  // down
        try await settle { model.selected?.text == "b" }
        XCTAssertEqual(model.selected?.text, "b")
        // Down and up again pass over a day's heading.
        history.restore(HistoryEntry(text: "old", date: now.addingTimeInterval(-3 * 86_400)), before: nil)
        try await settle { table.numberOfRows == 5 }
        window.sendEvent(key("\u{F701}", 125, in: window))
        try await settle { model.selected?.text == "old" }
        XCTAssertEqual(model.selected?.text, "old")
        window.sendEvent(key("\u{F700}", 126, in: window))
        try await settle { model.selected?.text == "b" }
        XCTAssertEqual(model.selected?.text, "b")
        model.delete(id("old", model))
        try await settle { table.numberOfRows == 3 }  // or the list, still redrawing, can take the keys back after ⌘F
        XCTAssertTrue(window.performKeyEquivalent(with: key("f", 3, command: true, in: window)))
        // The field opens with an animation, which a busy Mac stretches.
        func searching() -> Bool { (window.firstResponder as? NSTextView)?.delegate is NSSearchField }
        try await settle { searching() }
        try await Task.sleep(for: .milliseconds(300))  // long enough for the list to take them back
        XCTAssertTrue(searching(), "the field keeps the keys: \(String(describing: window.firstResponder))")
        // In the field, Delete is the field's own.
        window.sendEvent(key("\u{7F}", 51, in: window))
        try await settle()
        XCTAssertEqual(history.entries.count, 2)
        window.close()
    }

    private func find<V: NSView>(_ type: V.Type, in view: NSView) -> V? {
        if let view = view as? V { return view }
        for subview in view.subviews {
            if let found = find(type, in: subview) { return found }
        }
        return nil
    }

    /// ⌘Z in the search field takes back typing and never a Delete; on the list, the other way round.
    func testTypingAndDeletingNeverUndoEachOther() async throws {
        let history = history(["alpha", "beta"])
        let (window, model, _) = try await open(history)
        let list = try XCTUnwrap(window.firstResponder as? NSTableView)
        model.delete(id("alpha", model))
        try await settle { list.numberOfRows == 2 }
        model.find()
        try await settle { (window.firstResponder as? NSTextView)?.delegate is NSSearchField }
        try await Task.sleep(for: .milliseconds(300))  // long enough for the list to take the keys back
        let field = try XCTUnwrap(window.firstResponder as? NSTextView)
        window.sendEvent(key("b", 11, in: window))
        window.sendEvent(key("e", 14, in: window))
        try await settle { history.search == "be" }
        XCTAssertEqual(history.search, "be")
        perform("undo:", in: window)
        try await settle { field.string.isEmpty && history.search.isEmpty }
        XCTAssertEqual([field.string, history.search], ["", ""], "the list follows the field")
        perform("redo:", in: window)
        try await settle { field.string == "be" && history.search == "be" }
        XCTAssertEqual([field.string, history.search], ["be", "be"])
        perform("undo:", in: window)
        perform("undo:", in: window)  // nothing left to undo in the field
        try await settle { history.search.isEmpty }
        XCTAssertEqual(history.search, "")
        XCTAssertEqual(history.entries.map(\.text), ["beta"], "the field's undo left the Delete alone")
        field.insertText("be", replacementRange: NSRange(location: NSNotFound, length: 0))
        try await settle { history.search == "be" }
        window.makeFirstResponder(list)
        try await settle()
        perform("undo:", in: window)
        try await settle { history.entries.count == 2 }
        XCTAssertEqual(history.entries.map(\.text), ["alpha", "beta"])
        XCTAssertEqual(history.search, "be", "the list's undo left the typing alone")
        model.delete(id("beta", model))
        model.clearAll()
        perform("undo:", in: window)
        try await settle()
        XCTAssertEqual(history.entries.map(\.text), [])
        window.close()
        XCTAssertFalse(model.undo.canUndo)
    }

    /// Rows stop under the title, the List draws no highlight of its own, and reopening keeps the size.
    func testTheWindowsListSitsUnderItsTitleWithNoHighlightOfItsOwn() async throws {
        let history = history((0..<40).map { "dictation \($0)" })
        let (window, model, windows) = try await open(history)
        model.selection = history.entries[1].id
        let content = try XCTUnwrap(window.contentView)
        let table = try XCTUnwrap(find(NSTableView.self, in: content))
        try await settle { table.selectedRowIndexes.count == 1 }
        XCTAssertEqual(table.selectionHighlightStyle, .none)
        XCTAssertEqual(table.selectedRowIndexes.count, 1, "still selected")
        let scroll = try XCTUnwrap(table.enclosingScrollView)
        XCTAssertLessThanOrEqual(scroll.convert(scroll.bounds, to: nil).maxY, window.contentLayoutRect.maxY)
        let size = window.frame.size
        window.close()
        let again = windows.history(history) { _, _ in }
        XCTAssertEqual(again.frame.size, size)
        again.close()
    }

    func testAFullHistoryOfLongDictationsStaysQuick() async throws {
        let long = String(repeating: "A long dictated sentence that goes on for a while. ", count: 40)
        let entries = (0..<500).map { HistoryEntry(text: "\($0) " + long, date: now.addingTimeInterval(-Double($0) * 7200)) }
        try JSONEncoder().encode(entries).write(to: file)
        let history = history()
        func seconds(_ work: () -> Void) -> TimeInterval {
            let start = Date()
            work()
            return Date().timeIntervalSince(start)
        }
        var shown: (NSWindow, Windows)?
        let opening = seconds {
            let windows = Windows()
            let window = windows.history(history) { _, _ in }
            window.alphaValue = 0
            window.orderFront(nil)
            window.layoutIfNeeded()
            shown = (window, windows)
        }
        let model = model(history)
        let change = seconds { history.search = "49" }
        let back = seconds { history.search = "" }
        print(String(format: "500 long dictations: open %.0f ms, search %.1f ms, clear search %.1f ms", opening * 1000, change * 1000, back * 1000))
        XCTAssertEqual(model.rows.count, 500)
        XCTAssertLessThan(opening, 2)
        XCTAssertLessThan(max(change, back), 0.5)
        shown?.0.close()
    }

    func testPasteAgainClosesTheWindowFirstAndClosingLetsGo() async throws {
        let history = history(["a", "b"])
        var closedFirst: Bool?
        weak var model: HistoryModel?
        weak var window: NSWindow?
        do {
            var shown: NSWindow?
            let opened = try await open(history) { _, _ in closedFirst = shown?.isVisible == false }
            shown = opened.0
            window = opened.0
            model = opened.1
            opened.1.delete(id("b", opened.1))
            opened.1.pasteAgain(id("a", opened.1))
            shown = nil
        }
        try await settle { closedFirst != nil && window == nil && model == nil }
        XCTAssertEqual(closedFirst, true)
        XCTAssertNil(window)
        XCTAssertNil(model)
    }
}
