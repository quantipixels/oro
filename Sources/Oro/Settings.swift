import OroCore
import OroSpeech
import ServiceManagement
import SwiftUI

enum Mode: String {
    case hold, toggle
}

/// The pages of the Settings window, in the sidebar's order.
enum SettingsPage: CaseIterable {
    case general, audio, model, permissions, about

    var title: String {
        switch self {
        case .general: "General"
        case .audio: "Microphone & Audio"
        case .model: "Model & Engine"
        case .permissions: "Permissions"
        case .about: "About"
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .audio: "mic"
        case .model: "cpu"
        case .permissions: "lock"
        case .about: "info.circle"
        }
    }
}

/// Saved choices plus the live state the settings window shows.
final class Settings: ObservableObject {
    private let defaults: UserDefaults

    @Published var mode: Mode { didSet { defaults.set(mode.rawValue, forKey: Config.Key.mode) } }
    @Published var hotkey: Hotkey { didSet { defaults.set(try? JSONEncoder().encode(hotkey), forKey: Config.Key.hotkey) } }
    @Published var model: SpeechModel { didSet { defaults.set(model.rawValue, forKey: Config.Key.model) } }
    /// How long the hotkey is held before Oro starts, so a quick tap keeps the key's usual job.
    @Published var holdDelay: Double { didSet { defaults.set(holdDelay, forKey: Config.Key.holdDelay) } }
    /// Up to three languages the user speaks; the model is held to their alphabet.
    @Published var languages: [SpokenLanguage] { didSet { defaults.set(languages.map(\.rawValue), forKey: Config.Key.languages) } }
    @Published var listenForWords: Bool { didSet { defaults.set(listenForWords, forKey: Config.Key.listenForWords) } }
    @Published var pasteOnLateClick: Bool { didSet { defaults.set(pasteOnLateClick, forKey: Config.Key.pasteOnLateClick) } }
    /// Whether the pill is drawn. Off, the menu-bar icon shows its problems instead.
    @Published var showPill: Bool { didSet { defaults.set(showPill, forKey: Config.Key.showPill) } }
    /// The permanent id of the microphone picked in the menu-bar panel; nil follows the system's input.
    @Published var microphone: String? { didSet { defaults.set(microphone, forKey: Config.Key.microphone) } }
    @Published var spotterDownloading = false
    @Published var recordingHotkey = false
    @Published var page = SettingsPage.general  // not saved
    /// Why Open at login could not be changed.
    @Published var loginError: String?
    @Published var downloading: [SpeechModel: Double] = [:]
    @Published var status = "Loading…"
    @Published var state = Status.writing
    @Published var startAtLogin = SMAppService.mainApp.status == .enabled {
        didSet {
            guard startAtLogin != (SMAppService.mainApp.status == .enabled) else { return }
            do {
                try startAtLogin ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
                loginError = nil
            } catch {
                loginError = "Could not change Open at login: \(error.localizedDescription)"
                startAtLogin = SMAppService.mainApp.status == .enabled
            }
        }
    }

    func refreshStartAtLogin() {
        loginError = nil  // Settings is opening again
        let enabled = SMAppService.mainApp.status == .enabled
        if startAtLogin != enabled { startAtLogin = enabled }
    }

    /// `saving` is false for the command line: its arguments (`-model v2`) read like saved choices,
    /// so a first launch would look like an earlier user's and keep the wrong hotkey.
    init(
        defaults: UserDefaults = .standard,
        saving: Bool = true,
        v3Downloaded: () -> Bool = { SpeechModel.v3.isDownloaded },
        historyExists: () -> Bool = { FileManager.default.fileExists(atPath: Config.Paths.history.path) }
    ) {
        self.defaults = defaults
        // Evaluate prior usage before writing default hotkey or model.
        let hasHistory = historyExists()
        let usedBefore = defaults.object(forKey: Config.Key.mode) != nil
            || defaults.object(forKey: Config.Key.model) != nil
            || defaults.string(forKey: Config.Key.whatsNewShown) != nil
            || hasHistory
        mode = Mode(rawValue: defaults.string(forKey: Config.Key.mode) ?? "") ?? .hold
        if let saved = defaults.data(forKey: Config.Key.hotkey).flatMap({ try? JSONDecoder().decode(Hotkey.self, from: $0) }) {
            hotkey = saved
        } else {
            // New installs hold fn; anyone who used Oro before keeps Right ⌥, the old default.
            // Saved now, so the choice holds on later launches.
            let chosen: Hotkey = usedBefore ? .rightOption : .fn
            if saving { defaults.set(try? JSONEncoder().encode(chosen), forKey: Config.Key.hotkey) }
            hotkey = chosen
        }
        if let savedModel = defaults.string(forKey: Config.Key.model).flatMap(SpeechModel.init(rawValue:)) {
            model = savedModel
        } else {
            // Resolve once: saved key -> v3 on disk -> prior dictation history -> .tinyAsr.
            // Saved now so later launches do not re-decide.
            let chosen: SpeechModel = (v3Downloaded() || hasHistory) ? .v3 : .tinyAsr
            if saving { defaults.set(chosen.rawValue, forKey: Config.Key.model) }
            model = chosen
        }
        holdDelay = defaults.object(forKey: Config.Key.holdDelay) as? Double ?? 0.3
        languages = (defaults.stringArray(forKey: Config.Key.languages) ?? ["en"]).compactMap(SpokenLanguage.init(rawValue:))
        listenForWords = defaults.bool(forKey: Config.Key.listenForWords)
        pasteOnLateClick = defaults.object(forKey: Config.Key.pasteOnLateClick) as? Bool ?? true
        showPill = defaults.object(forKey: Config.Key.showPill) as? Bool ?? true
        microphone = defaults.string(forKey: Config.Key.microphone)
    }
}
