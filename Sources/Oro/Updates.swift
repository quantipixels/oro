import AppKit

/// Offering updates and showing what's new, kept out of the dictation code in main.swift.
extension Oro {
    // MARK: Updates

    @objc func checkForUpdates() {
        updater.check { [weak self] version in
            guard let self else { return }
            if let version { return offerUpdateWhenIdle(version) }
            let status = updater.status
            whenIdle {
                let alert = NSAlert()
                alert.messageText = status
                alert.informativeText = status.hasPrefix(Updater.failurePrefix) ? "" : "You have the latest version."
                NSApp.activate()
                alert.runModal()
            }
        }
    }

    @objc func installUpdate() {
        guard !updater.busy, let version = updater.available else { return }
        offerUpdate(version)
    }

    /// A dialog takes focus, and the paste goes wherever focus is, so a found
    /// update waits until dictation is finished. The menu shows it meanwhile.
    func offerUpdateWhenIdle(_ version: String) {
        whenIdle { [weak self] in self?.offerUpdate(version) }
    }

    func whenIdle(_ job: @escaping () -> Void) {
        guard machine.isWorking else { return job() }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { [weak self] in self?.whenIdle(job) }
    }

    /// Asks before installing, since Oro restarts to finish.
    func offerUpdate(_ version: String) {
        let alert = NSAlert()
        alert.messageText = "\(Brand.name) \(version) is available"
        alert.informativeText = "You have \(updater.current). \(Brand.name) restarts to finish; your settings and history are kept."
        if machine.hasWaiting { alert.informativeText += " Dictation still waiting for a speech model will be lost." }
        alert.addButton(withTitle: "Install and Restart")
        alert.addButton(withTitle: "Later")
        alert.addButton(withTitle: "What's New")
        NSApp.activate()
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            updater.install { [weak self] message in
                self?.whenIdle {
                    let alert = NSAlert()
                    alert.messageText = message
                    NSApp.activate()
                    alert.runModal()
                }
            }
        case .alertThirdButtonReturn:
            // Fetching takes a moment, in which you may start dictating again.
            updater.notes(for: version) { [weak self] notes in
                self?.whenIdle {
                    self?.showWhatsNew(version, notes)
                    self?.offerUpdate(version)
                }
            }
        default: break
        }
    }

    // MARK: What's new

    /// Once per version: the first launch after an update shows what changed.
    /// A fresh install (nothing dictated yet) shows nothing; Settings is open for setup.
    func whatsNewAfterUpdate() {
        let key = Config.Key.whatsNewShown
        let shown = UserDefaults.standard.string(forKey: key)
        UserDefaults.standard.set(updater.current, forKey: key)
        let installedBefore = shown != nil || !history.entries.isEmpty
        if shown != updater.current, installedBefore { showCurrentNotes() }
    }

    /// The notes for this version, bundled from releases/<version>.md.
    @objc func showCurrentNotes() {
        let file = Bundle.main.url(forResource: "WhatsNew", withExtension: "md")
        showWhatsNew(updater.current, file.flatMap { try? String(contentsOf: $0, encoding: .utf8) })
    }

    func showWhatsNew(_ version: String, _ notes: String?) {
        let alert = NSAlert()
        alert.messageText = "What's new in \(Brand.name) \(version)"
        alert.informativeText = notes.map(Self.highlights) ?? "The notes for this version aren't available."
        NSApp.activate()
        alert.runModal()
    }

    /// Keeps the release notes' bullets, as plain text: the install and
    /// requirement lines are for the download page, not the app.
    nonisolated static func highlights(_ notes: String) -> String {
        notes.split(separator: "\n")
            .filter { $0.hasPrefix("- ") }
            .map { "• " + $0.dropFirst(2).replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "`", with: "") }
            .joined(separator: "\n\n")
    }
}
