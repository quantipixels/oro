import AppKit
import Combine

/// An app Paste Again can go back to. Tests stand in for it.
protocol FrontApp: AnyObject {
    var processIdentifier: pid_t { get }
    var isTerminated: Bool { get }
}
extension NSRunningApplication: FrontApp {}

/// The dictations of one day under its heading, newest first.
struct HistoryDay: Identifiable {
    let id: Date
    let title: String
    var entries: [HistoryEntry]
}

/// `entries` by day, in their order.
func historyDays(_ entries: [HistoryEntry], now: Date, calendar: Calendar = .current, locale: Locale = .current) -> [HistoryDay] {
    var days: [HistoryDay] = [], places: [Date: Int] = [:]
    for entry in entries {
        let day = calendar.startOfDay(for: entry.date)
        if let place = places[day] {
            days[place].entries.append(entry)
        } else {
            places[day] = days.count
            days.append(HistoryDay(id: day, title: dayTitle(day, now: now, calendar: calendar, locale: locale), entries: [entry]))
        }
    }
    return days
}

/// "Today", "Yesterday", then the day and date, with the year when it isn't this one.
private func dayTitle(_ day: Date, now: Date, calendar: Calendar, locale: Locale) -> String {
    switch daysBetween(day, now, calendar) {
    case 0: return "Today"
    case 1: return "Yesterday"
    default:
        let style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
            .weekday(.wide).day().month(.wide)
        return day.formatted(calendar.isDate(day, equalTo: now, toGranularity: .year) ? style : style.year())
    }
}

/// What the History window shows and does. It lasts as long as the window.
final class HistoryModel: ObservableObject {
    let history: History
    /// The rows that match the search, worked out once for each change.
    @Published private(set) var days: [HistoryDay] = []
    @Published var selection: UUID?
    @Published private(set) var copied = false
    @Published var confirmingClear = false
    /// Deletes only. The window keeps typing in the search field apart, so neither undoes the other.
    let undo = UndoManager()
    /// Hands text to the app to go back to, or to none when it has quit.
    var paste: (String, FrontApp?) -> Void = { _, _ in }
    /// Moves the keys to the search field.
    var find: () -> Void = {}
    /// The search field's text, or nil when there is no field.
    var searchText: () -> String? = { nil }
    private(set) var back: FrontApp?
    private let copyText: (String) -> Void
    private var copies = 0
    private var watchers: Set<AnyCancellable> = []

    init(history: History, clock: @escaping () -> Date = Date.init, calendar: Calendar = .autoupdatingCurrent,
         locale: Locale = .autoupdatingCurrent, copyText: @escaping (String) -> Void = copyToClipboard) {
        self.history = history
        self.copyText = copyText
        undo.groupsByEvent = false  // each Delete is its own step
        // Posted at midnight, and after a sleep over it; the others move "today" too.
        let moved = [Notification.Name.NSCalendarDayChanged, .NSSystemClockDidChange, .NSSystemTimeZoneDidChange]
            .map { NotificationCenter.default.publisher(for: $0) }
        let now = Publishers.MergeMany(moved).receive(on: DispatchQueue.main).map { _ in clock() }.prepend(clock())
        history.$entries.combineLatest(history.$search, now)
            .sink { [weak self] entries, search, now in
                let found = search.isEmpty ? entries : entries.filter { $0.text.localizedCaseInsensitiveContains(search) }
                self?.days = historyDays(found, now: now, calendar: calendar, locale: locale)
                if let selection = self?.selection, !found.contains(where: { $0.id == selection }) { self?.selection = nil }
            }
            .store(in: &watchers)
        // The search field's own undo changes its text and tells nobody.
        let undone = [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange]
            .map { NotificationCenter.default.publisher(for: $0) }
        Publishers.MergeMany(undone)
            .sink { [weak self] _ in
                if let text = self?.searchText(), text != history.search { history.search = text }
            }
            .store(in: &watchers)
    }

    var rows: [HistoryEntry] { days.flatMap(\.entries) }
    var selected: HistoryEntry? { selection.flatMap(entry) }
    private func entry(_ id: UUID) -> HistoryEntry? { rows.first { $0.id == id } }

    /// Follows the last app in front that isn't Oro, starting with the first of `now` that isn't.
    func follow(_ now: [FrontApp?], then: AnyPublisher<FrontApp, Never>, own: pid_t = ProcessInfo.processInfo.processIdentifier) {
        back = now.compactMap { $0 }.first { $0.processIdentifier != own }
        then.filter { $0.processIdentifier != own }.sink { [weak self] in self?.back = $0 }.store(in: &watchers)
    }

    func copy(_ id: UUID?) {
        guard let entry = id.flatMap(entry) else { return }
        copyText(entry.text)
        copies += 1
        let this = copies
        copied = true
        DispatchQueue.main.asyncAfter(deadline: .now() + Design.Motion.pasted) { [weak self] in
            if self?.copies == this { self?.copied = false }
        }
    }

    func delete(_ id: UUID?) {
        let rows = rows
        guard let at = rows.firstIndex(where: { $0.id == id }) else { return }
        let entry = rows[at]
        let all = history.entries
        let next = all.firstIndex { $0.id == entry.id }.flatMap { all.indices.contains($0 + 1) ? all[$0 + 1].id : nil }
        if selection == id {
            selection = rows.indices.contains(at + 1) ? rows[at + 1].id : at > 0 ? rows[at - 1].id : nil
        }
        history.remove(entry)
        undo.beginUndoGrouping()
        undo.registerUndo(withTarget: self) { model in
            model.history.restore(entry, before: next)
            if model.entry(entry.id) != nil { model.selection = entry.id }
        }
        undo.setActionName("Delete")
        undo.endUndoGrouping()
    }

    func pasteAgain(_ id: UUID?) {
        guard let entry = id.flatMap(entry) else { return }
        paste(entry.text, back.flatMap { $0.isTerminated ? nil : $0 })
    }

    func clearAll() {
        undo.removeAllActions()  // or an undo would write cleared text back
        history.clear()
    }

    /// Lets go of what was deleted, and stops watching.
    func close() {
        undo.removeAllActions()
        watchers = []
        back = nil
    }
}
