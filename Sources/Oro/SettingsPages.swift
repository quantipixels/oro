import OroSpeech
import SwiftUI

struct GeneralPage: View {
    @ObservedObject var settings: Settings
    let facts: PermissionFacts
    let actions: SettingsActions

    var body: some View {
        SettingsGroup(title: "Hotkey") {
            SettingsRow(title: "Dictation key") {
                Button(settings.recordingHotkey ? "Press a key… (Esc cancels)" : settings.hotkey.name, action: actions.changeHotkey)
                    .buttonStyle(FieldButtonStyle(minWidth: Design.Prefs.hotkeyField))
                    .disabled(!settings.recordingHotkey && facts.accessibility != .working)
                    .accessibilityLabel(settings.recordingHotkey ? "Press a key, Esc cancels"
                        : "Dictation key, \(settings.hotkey.name). Change")
            }
            SettingsLine()
            SettingsRow(title: "When pressed",
                        note: settings.mode == .hold ? "Speak while you hold the key." : "Press once to start, again to stop.") {
                PopUp(name: "When pressed", value: modeName(settings.mode)) {
                    ForEach([Mode.hold, .toggle], id: \.self) { choice(modeName($0), $0, $settings.mode) }
                }
            }
            // Only holding has a delay, so the row goes away when a press starts and stops.
            if settings.mode == .hold {
                SettingsLine()
                SettingsRow(title: "Start after", note: "A quicker tap keeps the key’s usual job.") {
                    PopUp(name: "Start after", value: delayName(settings.holdDelay)) {
                        ForEach([0, 0.15, 0.3, 0.5, 0.8], id: \.self) { choice(delayName($0), $0, $settings.holdDelay) }
                    }
                }
            }
        }
        SettingsGroup(title: "Pasting") {
            SettingsSwitch(title: "Paste when I click a text field",
                           note: "If no field was ready, the text waits \(Int(Config.LateClick.window)) seconds for your next click.",
                           isOn: $settings.pasteOnLateClick)
        }
        SettingsGroup {
            SettingsSwitch(title: "Show floating overlay", note: "With it off, the menu-bar icon shows problems.",
                           isOn: $settings.showPill)
        }
        SettingsGroup(title: "Startup", footer: settings.loginError) {
            SettingsSwitch(title: "Open at login", isOn: $settings.startAtLogin)
        }
    }

    /// A menu line that is ticked when chosen. An inline `Picker` would put a separator above and below.
    private func choice<Value: Equatable>(_ title: String, _ value: Value, _ selection: Binding<Value>) -> some View {
        Toggle(title, isOn: Binding(get: { selection.wrappedValue == value }, set: { _ in selection.wrappedValue = value }))
    }

    private func modeName(_ mode: Mode) -> String {
        mode == .hold ? "Hold to talk" : "Press to start and stop"
    }

    private func delayName(_ delay: Double) -> String {
        delay == 0 ? "No delay" : "\(delay.formatted()) seconds"
    }
}

/// The grey of a pop-up button and the hotkey field.
private struct FieldButtonStyle: ButtonStyle {
    var minWidth: CGFloat?
    var trail = Design.Prefs.fieldLead

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, minWidth: minWidth, trail: trail)
    }

    private struct Face: View {
        let label: ButtonStyleConfiguration.Label
        let pressed: Bool
        let minWidth: CGFloat?
        let trail: CGFloat
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: Design.Prefs.fieldRadius)
            label
                .lineLimit(1)
                .padding(.leading, Design.Prefs.fieldLead).padding(.trailing, trail)
                .frame(minWidth: minWidth)
                .frame(height: Design.Panel.button)
                .background(shape.fill(Design.Colour.field).overlay(shape.fill(pressed ? Design.Colour.hover : .clear)))
                .contentShape(shape)
                .opacity(enabled ? 1 : Design.Opacity.disabled)
        }
    }
}

/// A pop-up button only as wide as the words it shows: macOS's own is as wide as its longest choice.
private struct PopUp<Items: View>: View {
    let name: String
    let value: String
    @ViewBuilder var items: Items

    var body: some View {
        Menu {
            items
        } label: {
            HStack(spacing: Design.Space.keyCap) {
                Text(value)
                Image(systemName: "chevron.up.chevron.down").font(Design.Font.chevron).accessibilityHidden(true)
            }
        }
        .menuStyle(.button)
        .buttonStyle(FieldButtonStyle(trail: Design.Prefs.fieldTrail))
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel(name)
        .accessibilityValue(value)
    }
}

struct AudioPage: View {
    @ObservedObject var settings: Settings
    @ObservedObject var session: SettingsSession
    @ObservedObject var test: LevelTest
    let facts: PermissionFacts

    /// The panel's rules for which row is ticked.
    private var state: PanelState {
        var state = PanelState(header: .status(""))
        state.inputs = session.inputs
        state.chosen = settings.microphone
        state.defaultInput = session.defaultInput
        return state
    }

    var body: some View {
        let state = state
        SettingsGroup(title: "Input") {
            let following = session.inputs.first { $0.device == session.defaultInput }
            row(nil, "Automatic", note: following.map { "Follows your Mac, now \($0.name)" } ?? "Follows your Mac",
                symbol: "arrow.triangle.2.circlepath", chosen: state.filled == nil)
            ForEach(session.inputs, id: \.id) { input in
                SettingsLine()
                row(input.id, input.name, symbol: input.symbol, chosen: state.filled == input.id)
            }
        }
        SettingsGroup(footer: "Oro mutes other sound while you speak, when your output can be muted. "
            + "If the chosen microphone is unplugged or won’t start, Oro uses your Mac’s input and keeps what you’ve said.") {
            HStack(spacing: Design.Space.m) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Input level")
                    if let name = test.hearing { SettingsNote("Hearing \(name)") }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                LevelBars(level: test.level)
                button
            }
            .settingsRow()
        }
    }

    @ViewBuilder private var button: some View {
        if !facts.micAllowed {
            Button("Allow…") { settings.page = .permissions }
                .accessibilityLabel("Allow the microphone in Permissions")
        } else {
            Button(test.running ? "Stop" : "Test") {
                if test.running { test.stop() } else { test.start(input: settings.microphone) }
            }
            .accessibilityLabel(test.running ? "Stop testing the microphone" : "Test the microphone")
        }
    }

    private func row(_ id: String?, _ name: String, note: String? = nil, symbol: String, chosen: Bool) -> some View {
        Button { settings.microphone = id } label: {
            HStack(spacing: Design.Space.s) {
                SettingsTick(on: chosen)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name)
                    if let note { SettingsNote(note) }
                }
                Spacer(minLength: 0)
                Image(systemName: symbol).foregroundStyle(Design.Colour.dim).accessibilityHidden(true)
            }
            .settingsRow()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }
}

private struct LevelBars: View {
    let level: CGFloat
    private typealias Size = Design.Prefs

    var body: some View {
        let lit = Int((level * CGFloat(Size.bars)).rounded())
        HStack(spacing: Size.barGap) {
            ForEach(0..<Size.bars, id: \.self) { bar in
                Capsule().fill(bar < lit ? Design.Colour.dim : Design.Colour.track)
                    .frame(width: Size.bar.width, height: Size.bar.height)
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Input level")
        .accessibilityValue("\(Int(level * 100)) percent")
    }
}

struct ModelPage: View {
    @ObservedObject var settings: Settings
    let actions: SettingsActions
    let downloaded: (SpeechModel) -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            SettingsGroup(title: "Speech model", footer: "Speech is turned into text on this Mac.") {
                ForEach(SpeechModel.allCases) { model in
                    if model != SpeechModel.allCases.first { SettingsLine() }
                    HStack(spacing: Design.Space.s) {
                        SettingsTick(on: settings.model == model && downloaded(model))
                        VStack(alignment: .leading, spacing: 0) {
                            Text(model.name)
                            SettingsNote(model.detail)
                        }
                        .accessibilityElement(children: .combine)
                        Spacer(minLength: 0)
                        action(model)
                    }
                    .settingsRow()
                }
            }
            // Loading, downloading or what went wrong.
            HStack(spacing: Design.Space.s) {
                StatusDot(status: settings.state)
                SettingsNote(settings.status)
            }
            .padding(.horizontal, Design.Prefs.rowSide)
            .accessibilityElement(children: .combine)
        }
        SettingsGroup {
            SettingsRow(title: "Languages", note: languageNote) {
                PopUp(name: "Languages", value: languageMenuTitle) {
                    Button("Any (Auto)") { settings.languages = [] }
                    Divider()
                    if settings.model.isCohere {
                        ForEach(settings.model.selectableLanguages, id: \.self) { language in
                            Toggle(language.name, isOn: chosenSingle(language))
                        }
                    } else {
                        ForEach(settings.model.selectableLanguages, id: \.self) { language in
                            Toggle(language.name, isOn: chosen(language))
                                .disabled(!settings.languages.contains(language) && settings.languages.count >= 3)
                        }
                    }
                }
                .disabled(!settings.model.supportsLanguages)
            }
        }
        SettingsGroup(title: "Your words") {
            SettingsSwitch(title: "Listen for my words", note: wordsNote, isOn: $settings.listenForWords)
                .disabled(settings.spotterDownloading || !settings.model.supportsWordSpotter)
            SettingsLine()
            SettingsRow(title: "Word list") {
                Button("Edit…", action: actions.editWords).accessibilityLabel("Edit the word list")
            }
        }
    }

    private var wordsNote: String {
        switch settings.model {
        case .tinyAsr:
            return "Word fixes and context biasing from your word list are always on. Acoustic spotting is Parakeet-only (100 MB download)."
        case .cohere2Nano:
            return "Word fixes from your word list still apply. Acoustic spotting is Parakeet-only (100 MB download)."
        case .v3, .v2:
            return settings.spotterDownloading ? "Downloading the helper model…" : "Spells names from your word list. 100 MB download."
        }
    }

    private var languageNote: String {
        switch settings.model {
        case .v2:
            return "Parakeet v2 writes English only."
        case .tinyAsr:
            return "TinyASR writes English only."
        case .cohere2Nano:
            return "Auto-detects, or uses a single European language when picked."
        case .v3:
            if settings.languages.isEmpty { return "Up to three. Oro may mix in other alphabets." }
            if languageHint(settings.languages) == nil { return "These use different alphabets, so Oro can’t hold to one." }
            return "Up to three. Oro keeps to their alphabet."
        }
    }

    private var languageMenuTitle: String {
        let active = settings.model.activeLanguages(from: settings.languages)
        return active.isEmpty ? "Any (Auto)" : active.map(\.name).joined(separator: ", ")
    }

    private func chosen(_ language: SpokenLanguage) -> Binding<Bool> {
        Binding {
            settings.languages.contains(language)
        } set: { on in
            settings.languages.removeAll { $0 == language }
            if on { settings.languages.append(language) }
        }
    }

    private func chosenSingle(_ language: SpokenLanguage) -> Binding<Bool> {
        Binding {
            settings.model.activeLanguages(from: settings.languages) == [language]
        } set: { on in
            settings.languages = on ? [language] : []
        }
    }

    /// One action per model: download it, follow its download or use it. The one in use has its tick.
    @ViewBuilder private func action(_ model: SpeechModel) -> some View {
        if let progress = settings.downloading[model] {
            ProgressView(value: progress).frame(width: Design.Size.progress)
                .accessibilityLabel("Downloading \(model.name)")
        } else if !downloaded(model) {
            if model.isTinyAsr {
                SettingsNote("Reinstall Oro")
            } else {
                Button("Download") { actions.download(model) }.accessibilityLabel("Download \(model.name)")
            }
        } else if settings.model != model {
            Button("Use") { settings.model = model }.accessibilityLabel("Use \(model.name)")
        }
    }
}

struct AboutPage: View {
    @ObservedObject var updater: Updater
    let actions: SettingsActions

    var body: some View {
        VStack(spacing: Design.Space.m) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .frame(width: Design.Prefs.iconArt, height: Design.Prefs.iconArt)
                .padding((Design.Prefs.icon - Design.Prefs.iconArt) / 2)
                .accessibilityHidden(true)
            VStack(spacing: Design.Space.xxs) {
                Text(Brand.name).font(Design.Font.appName).accessibilityAddTraits(.isHeader)
                Text("Version \(updater.current)").foregroundStyle(Design.Colour.secondary)
            }
            HStack(spacing: Design.Space.s) {
                Button("What’s New", action: actions.whatsNew)
                if let version = updater.available {
                    Button("Install \(version)…", action: actions.installUpdate).disabled(updater.busy)
                } else {
                    Button("Check for Updates") { updater.check() }.disabled(updater.busy)
                }
            }
            .padding(.top, Design.Space.m)
            if !updater.status.isEmpty { SettingsNote(updater.status) }
        }
        .frame(maxWidth: .infinity)
        .padding(.top, Design.Prefs.aboutTop)
    }
}
