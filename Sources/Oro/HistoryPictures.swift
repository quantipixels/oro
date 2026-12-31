import AppKit

/// Pictures of the History window for `--render-settings`: made-up dictations in a folder of
/// their own, in a window far off screen.
@MainActor
enum HistoryPictures {
    static func write(to folder: URL) async throws {
        let calendar = Calendar.current
        let today = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: Date())!
        let said: [(days: Int, hour: Int, minute: Int, text: String)] = [
            (1, 23, 16, "Let’s keep the first version small. One screen, one job, and nothing to configure."),
            (0, 6, 10, "Remind me to book the train before Wednesday."),
            (0, 6, 57, "Thanks for the quick turnaround. I’ll read it tonight and send notes in the morning."),
            (0, 8, 50, "Add PostgreSQL to the word list so it stops writing postgres."),
            (0, 9, 15, "The export fails when the file name has a slash in it. Steps to reproduce are in the ticket."),
            (0, 9, 38, "Can you move the pricing review to Friday? I’d like finance in the room before we commit to anything."),
        ]
        let entries = said.reversed().map { said in
            let day = calendar.date(byAdding: .day, value: -said.days, to: today)!
            return HistoryEntry(text: said.text, date: calendar.date(bySettingHour: said.hour, minute: said.minute, second: 0, of: day)!)
        }
        let long = (0..<6).flatMap { _ in entries }.map { HistoryEntry(text: $0.text, date: $0.date) }
        let states: [(name: String, entries: [HistoryEntry], search: String, unsaved: Bool)] = [
            ("selection", entries, "", false), ("search", entries, "the", false), ("no-matches", entries, "zebra", false),
            ("empty", [], "", false), ("problem", entries, "", true), ("scrolled", long, "", false),
        ]
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("oro-pictures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        for state in states {
            for dark in [false, true] {
                let file = scratch.appendingPathComponent("\(state.name)-\(dark)/history.json")
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                try JSONEncoder().encode(state.entries).write(to: file)
                let history = History(file: file)
                history.search = state.search
                if state.unsaved {  // a folder that can't be written brings up the problem sentence
                    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: file.deletingLastPathComponent().path)
                    history.remove(HistoryEntry(text: "", date: today))  // saves, and fails
                    history.flush()
                    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.deletingLastPathComponent().path)
                }
                // On the app, not the window: the search field takes its text colour from the app.
                NSApplication.shared.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let windows = Windows()
                var model: HistoryModel?
                let window = windows.history(history, model: {
                    let made = HistoryModel(history: $0, clock: { today }, copyText: { _ in })
                    model = made
                    return made
                }, paste: { _, _ in })
                if state.name == "selection" || state.name == "problem" { model?.selection = entries[1].id }
                window.setContentSize(NSSize(width: Design.Size.history.width, height: Design.Size.historyMin.height + Design.Space.xl))
                window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
                window.orderFront(nil)
                try await Task.sleep(for: .seconds(1))  // lets the window lay itself out
                if state.name == "scrolled", let list = window.contentView.flatMap({ scrollView(in: $0) }) {
                    list.contentView.scroll(to: NSPoint(x: 0, y: list.contentView.bounds.minY + 130))
                    list.reflectScrolledClipView(list.contentView)
                    try await Task.sleep(for: .seconds(1))
                }
                let content = window.contentView!.superview!
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let picture = folder.appendingPathComponent("history-\(state.name)-\(dark ? "dark" : "light").png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: picture)
                print(picture.path)
                window.close()
            }
        }
        NSApplication.shared.appearance = nil
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let found = scrollView(in: subview) { return found }
        }
        return nil
    }
}
