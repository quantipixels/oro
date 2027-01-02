import AppKit

struct HistoryEntry: Codable, Identifiable {
    var id = UUID()
    let text: String
    let date: Date
}

/// The last 500 dictations, kept in Application Support/Oro/history.json.
final class History: ObservableObject {
    /// Why History isn't saved or cleared, in the words its window shows.
    enum Problem: String {
        case notDeleted = "Some dictated text couldn't be deleted. Unlock Oro's files, then click Clear All again."
        case blocked = "New dictations aren't being saved, because your old History can't be read. Clear All deletes it and starts again."
        case notSaved = "History couldn't be saved. Check that your disk isn't full, then dictate again."
    }

    @Published private(set) var entries: [HistoryEntry] = []
    @Published private(set) var problem: Problem?
    /// True while dictated text may be on disk outside the list.
    @Published private var hasKeptText = false
    /// What its window is searching for, kept while that window is closed.
    @Published var search = ""
    var canClear: Bool { !entries.isEmpty || hasKeptText }
    private let file: URL
    /// False when an unreadable file is still in place, so a save would destroy it.
    private var canSave = true
    /// What last went wrong on disk, and `hasKeptText` as saves see it. Used only on `saving` once it has started.
    private var saveFailed = false, deleteFailed = false, keptText = false

    init(file: URL = Config.Paths.history) {
        self.file = file
        do {
            entries = try JSONDecoder().decode([HistoryEntry].self, from: Data(contentsOf: file))
        } catch CocoaError.fileReadNoSuchFile {
            // Nothing dictated yet.
        } catch {
            log("history can't be read: \(error.localizedDescription)")
            setAside()
        }
        keptText = !canSave || keptCopies()?.isEmpty != true
        hasKeptText = keptText
        problem = canSave ? nil : .blocked
    }

    /// The copies kept aside, or nil when the folder can't be listed.
    private func keptCopies() -> [URL]? {
        let folder = file.deletingLastPathComponent()
        do {
            return try FileManager.default.contentsOfDirectory(atPath: folder.path)
                .filter { Config.Paths.isUnreadable($0, of: file) }
                .map(folder.appendingPathComponent)
        } catch CocoaError.fileReadNoSuchFile {
            return []
        } catch {
            return nil
        }
    }

    private func setAside() {
        var copy = 1
        while FileManager.default.fileExists(atPath: Config.Paths.unreadable(file, copy: copy).path) { copy += 1 }
        let kept = Config.Paths.unreadable(file, copy: copy)
        do {
            try FileManager.default.moveItem(at: file, to: kept)
            log("history kept aside as \(kept.lastPathComponent)")
        } catch {
            canSave = false
            log("history can't be moved aside, so nothing will be saved: \(error.localizedDescription)")
        }
    }

    func add(_ text: String) {
        entries.insert(HistoryEntry(text: text, date: .now), at: 0)
        entries = Array(entries.prefix(500))
        save()
    }

    func remove(_ entry: HistoryEntry) {
        entries.removeAll { $0.id == entry.id }
        save()
    }

    /// Puts a deleted dictation back before the one that followed it, or else at the end.
    func restore(_ entry: HistoryEntry, before next: UUID?) {
        guard !entries.contains(where: { $0.id == entry.id }) else { return }
        entries.insert(entry, at: entries.firstIndex { $0.id == next } ?? entries.count)
        entries = Array(entries.prefix(500))
        save()
    }

    /// Deletes the list, the file and every copy kept aside.
    func clear() {
        entries = []
        // Waits for queued saves, so none can write the old text back afterwards.
        saving.sync {
            let copies = keptCopies()
            deleteFailed = copies == nil
            // unlink, not removeItem: a folder under one of these names is never deleted with its contents.
            for url in (copies ?? []) + [file] where unlink(url.path) != 0 && errno != ENOENT {
                log("history not cleared: \(String(cString: strerror(errno)))")
                deleteFailed = true
            }
            if !FileManager.default.fileExists(atPath: file.path) { canSave = true }
            keptText = deleteFailed || !canSave
            report(canSave: canSave)
        }
        save()
    }

    /// Called on `saving`, so the window hears of results in the order they happened.
    private func report(canSave: Bool) {
        let problem: Problem? = deleteFailed ? .notDeleted : !canSave ? .blocked : saveFailed ? .notSaved : nil
        let kept = keptText
        DispatchQueue.main.async { (self.problem, self.hasKeptText) = (problem, kept) }
    }

    /// Saves are written in order, off the main thread.
    private let saving = DispatchQueue(label: Config.Queue.history, qos: .utility)

    /// Waits for pending saves, so quitting keeps the last dictation.
    func flush() { saving.sync {} }

    private func save() {
        guard canSave else { return }
        let entries = entries, file = file
        saving.async {
            do {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(entries).write(to: file, options: .atomic)
                self.saveFailed = false
                // The file has just been replaced, so only a copy can still hold cleared text.
                if self.keptText, self.keptCopies()?.isEmpty == true { (self.keptText, self.deleteFailed) = (false, false) }
            } catch {
                self.saveFailed = true
                log("history not saved: \(error.localizedDescription)")
            }
            self.report(canSave: true)
        }
    }
}

/// Calendar days from `date` to `now`, counted from noon to noon. Where clocks go forward at midnight a
/// day starts at 1 o'clock, and from there to the next day's start is short of a whole day.
func daysBetween(_ date: Date, _ now: Date, _ calendar: Calendar) -> Int {
    func noon(_ date: Date) -> Date { calendar.date(bySettingHour: 12, minute: 0, second: 0, of: date) ?? date }
    return calendar.dateComponents([.day], from: noon(date), to: noon(now)).day ?? 0
}

/// How long ago a dictation was: "now", "26 min", then the time today, then the day.
func ageLabel(_ date: Date, now: Date = .now, calendar: Calendar = .current, locale: Locale = .current) -> String {
    let seconds = now.timeIntervalSince(date)
    if seconds < 60 { return "now" }
    if seconds < 3600 { return "\(Int(seconds / 60)) min" }
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone)
    let days = daysBetween(date, now, calendar)
    switch days {
    case 0: style = style.hour(.defaultDigits(amPM: .abbreviated)).minute()
    case 1: return "Yesterday"
    case 2..<7: style = style.weekday(.abbreviated)
    default: style = style.day().month(.abbreviated)
    }
    return date.formatted(style)
}

func copyToClipboard(_ text: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
}

/// Copies dictated text for a paste, tagged with `org.nspasteboard.TransientType` only
/// so clipboard managers skip it while History's manual Copy remains untagged.
func copyTransientToClipboard(_ text: String, to board: NSPasteboard = .general) {
    board.clearContents()
    board.setString(text, forType: .string)
    board.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
}
