import CoreAudio
import Foundation
import OroMac
import OroSpeech

/// What the menu-bar panel can be asked to do.
enum PanelAction: Hashable {
    case fix, copyLast, pasteAgain, copy(UUID), showAll
    case microphones, microphone(String?), models, model(SpeechModel), moreModels
    case settings, more
    // Under More, or a key.
    case editWords, whatsNew, checkForUpdates, installUpdate, quit, close
}

/// Everything the menu-bar panel says, as plain values, so tests and pictures can make any state.
struct PanelState {
    enum Header: Equatable {
        case hint(verb: String, key: String)
        case status(String)
        case blocked(title: String, detail: String)
    }
    enum Picker { case microphones, models }

    var header: Header
    var entries: [HistoryEntry] = []
    var now = Date()
    var inputs: [AudioInput] = []
    var chosen: String?
    var defaultInput: AudioDeviceID?
    var model = SpeechModel.v3
    var models: [SpeechModel] = []   // those downloaded
    var version = ""
    var update: String?
    /// What the updater is doing, while it is busy.
    var updating: String?

    static func header(micAllowed: Bool, accessibility: AccessibilityState, ready: Bool, status: String,
                       mode: Mode, key: String) -> Header {
        if accessibility != .working {
            let detail = switch accessibility {
            case .notAllowed: "Accessibility is turned off"
            case .allowedButHotkeyOff: "Hotkey isn’t running"
            case .trustedButCantPost: "Can’t post paste shortcuts"
            case .working: ""
            }
            return .blocked(title: "\(Brand.name) can’t paste yet", detail: detail)
        }
        if !micAllowed { return .blocked(title: "\(Brand.name) can’t hear you yet", detail: "Microphone is turned off") }
        guard ready else { return .status(status) }
        let key = key.replacingOccurrences(of: "Left ", with: "left ").replacingOccurrences(of: "Right ", with: "right ")
        return .hint(verb: mode == .hold ? "Hold" : "Press", key: key)
    }

    var last: HistoryEntry? { entries.first }
    var earlier: ArraySlice<HistoryEntry> { entries.dropFirst().prefix(4) }

    var lastAge: String {
        guard let last else { return "" }
        let age = ageLabel(last.date, now: now)
        return age == "now" ? "just now" : age.hasSuffix(" min") ? "\(age) ago" : age
    }

    /// The chosen microphone when it is connected.
    private var connected: AudioInput? { inputs.first { $0.id == chosen } }
    /// The microphone a take would hear now.
    var inUse: AudioInput? { connected ?? inputs.first { $0.device == defaultInput } }
    /// The row filled in the list: a missing choice leaves Automatic in use.
    var filled: String? { connected?.id }

    /// What can be picked, top to bottom, for the arrow keys.
    func actions(open: Picker?) -> [PanelAction] {
        var actions: [PanelAction] = []
        if case .blocked = header { actions.append(.fix) }
        if last != nil {
            actions += [.copyLast, .pasteAgain] + earlier.map { .copy($0.id) } + [.showAll]
        }
        actions.append(.microphones)
        if open == .microphones { actions += [.microphone(nil)] + inputs.map { .microphone($0.id) } }
        actions.append(.models)
        if open == .models { actions += models.map { .model($0) } + [.moreModels] }
        return actions + [.settings, .more]
    }

    struct MoreItem: Equatable {
        let title: String
        var action: PanelAction?   // nil is only words
        static let line = MoreItem(title: "")
    }

    var more: [MoreItem] {
        var items: [MoreItem] = []
        if let update { items += [MoreItem(title: "Install \(Brand.name) \(update)…", action: updating == nil ? .installUpdate : nil), .line] }
        items += [MoreItem(title: "Edit words…", action: .editWords), MoreItem(title: "What’s New", action: .whatsNew),
                  updating.map { MoreItem(title: $0) } ?? MoreItem(title: "Check for Updates…", action: .checkForUpdates), .line,
                  MoreItem(title: "\(Brand.name) \(version)"), MoreItem(title: "Quit \(Brand.name)", action: .quit)]
        return items
    }
}
