import OroMac
import SwiftUI

extension AudioInput {
    /// The panel's and Settings' picture of it.
    var symbol: String {
        switch kind {
        case .builtIn: "laptopcomputer"
        case .bluetooth: name.contains("AirPods") ? "airpodspro" : "headphones"
        case .display: "display"
        case .other: "mic"
        }
    }
}

struct PanelView: View {
    @ObservedObject var model: PanelModel
    @Environment(\.colorScheme) private var scheme
    private typealias Size = Design.Panel
    private var state: PanelState { model.state }

    var body: some View {
        VStack(spacing: 0) {
            header
            if let last = state.last { recent(last) } else { empty }
            divider()
            microphones
            models
            divider()
            footer
        }
        .padding(Size.padding)
        .frame(width: Size.width)
        .font(Design.Font.panel)
        .foregroundStyle(Design.Colour.pillText)
        .background {
            let shape = RoundedRectangle(cornerRadius: Size.radius)
            ZStack {
                SurfaceGlass(shape: shape, fill: Design.Colour.panelFill, opaque: Design.Colour.panelOpaque)
                shape.strokeBorder(Design.Colour.rim, lineWidth: Design.Size.rim)
                shape.inset(by: -Design.Size.hairline).strokeBorder(Design.Colour.hairline, lineWidth: Design.Size.hairline)
            }
        }
        .background {
            let cap = Design.Shadow.panelCap
            Image(nsImage: Design.Shadow.panel(dark: scheme == .dark))
                .resizable(capInsets: EdgeInsets(top: cap, leading: cap, bottom: cap, trailing: cap), resizingMode: .stretch)
                .padding(-Design.Shadow.panelRoom)
                .accessibilityHidden(true)
        }
        .fixedSize()
    }

    private func divider(inset: CGFloat = Design.Panel.inset) -> some View {
        Design.Colour.divider.frame(height: Size.divider)
            .padding(.horizontal, inset).padding(.vertical, Size.dividerRoom)
    }

    // MARK: Header

    @ViewBuilder private var header: some View {
        if case let .blocked(title, detail) = state.header {
            HStack(spacing: Size.inset) {
                Image(systemName: "exclamationmark.triangle").font(Design.Font.glyph).foregroundStyle(Design.Colour.warn)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Design.Space.xxs) {
                    Text(title)
                    Text(detail).font(Design.Font.panelNote).foregroundStyle(Design.Colour.dim)
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                button("Fix…", .fix)
            }
            .padding(.horizontal, Size.inset)
            .frame(height: Size.alert)
            divider(inset: 0)
        } else {
            HStack(spacing: Design.Space.s) {
                Text(Brand.name).font(Design.Font.panelTitle).accessibilityAddTraits(.isHeader)
                Spacer(minLength: 0)
                Group {
                    if case let .hint(verb, key) = state.header {
                        HStack(spacing: Design.Space.keyCap) {
                            Text(verb)
                            KeyCap(name: key, pressed: false).foregroundStyle(Design.Colour.pillText)
                            Text("to dictate")
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(verb) \(key) to dictate")
                    } else if case let .status(status) = state.header {
                        Text(status).lineLimit(2).multilineTextAlignment(.trailing)
                    }
                }
                .foregroundStyle(Design.Colour.dim)
            }
            .padding(.horizontal, Size.inset)
            .frame(height: Size.header)
        }
    }

    // MARK: Dictations

    private var empty: some View {
        Text("Your dictations will appear here.")
            .foregroundStyle(Design.Colour.dim)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Size.inset)
            .padding(.top, Size.emptyTop).padding(.bottom, Size.emptyBottom)
    }

    @ViewBuilder private func recent(_ last: HistoryEntry) -> some View {
        Text(last.text)
            .font(Design.Font.panelLast)
            .lineSpacing(Size.lastSpacing)
            .lineLimit(Size.lastLines)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, Size.inset)
            .padding(.top, Design.Space.xs)
        HStack(spacing: Size.buttonGap) {
            Text(state.lastAge).font(Design.Font.panelNote).foregroundStyle(Design.Colour.dim)
            Spacer(minLength: 0)
            button("Copy", .copyLast)
            button("Paste Again", .pasteAgain)
        }
        .padding(.leading, Size.inset).padding(.trailing, Size.inset)
        .padding(.top, Size.lastGap)
        if !state.earlier.isEmpty {
            Text("Earlier")
                .font(Design.Font.panelHeading)
                .foregroundStyle(Design.Colour.dim)
                .accessibilityAddTraits(.isHeader)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Size.inset)
                .frame(height: Size.heading, alignment: .bottom)
                .padding(.bottom, Design.Space.xxs)
        }
        ForEach(state.earlier) { entry in
            let age = ageLabel(entry.date, now: state.now)
            row(.copy(entry.id), label: "Copy: \(entry.text), \(age)") {
                Text(entry.text.replacingOccurrences(of: "\n", with: " ")).lineLimit(1)
                Spacer(minLength: 0)
                note(age, on: .copy(entry.id))
            }
        }
        row(.showAll, label: "Show All") {
            Text("Show All")
            Spacer()
            note("⌘Y", on: .showAll)
        }
        .padding(.top, state.earlier.isEmpty ? Design.Space.s : 0)
    }

    // MARK: Pickers

    @ViewBuilder private var microphones: some View {
        disclosure("Microphone", state.inUse?.name ?? "None", .microphones, open: model.open == .microphones)
        if model.open == .microphones {
            choice("Automatic", "arrow.triangle.2.circlepath", .microphone(nil), chosen: state.filled == nil)
            ForEach(state.inputs, id: \.id) { input in
                choice(input.name, input.symbol, .microphone(input.id), chosen: state.filled == input.id)
            }
        }
    }

    @ViewBuilder private var models: some View {
        disclosure("Model", state.model.name, .models, open: model.open == .models)
        if model.open == .models {
            ForEach(state.models) { model in
                choice(model.name, "waveform", .model(model), chosen: state.model == model)
            }
            choice("More models…", "arrow.down.circle", .moreModels, chosen: false)
        }
    }

    private func disclosure(_ title: String, _ value: String, _ action: PanelAction, open: Bool) -> some View {
        row(action, label: "\(title), \(value)") {
            Text(title)
            Spacer(minLength: 0)
            note(value, on: action).lineLimit(1)
            Image(systemName: open ? "chevron.down" : "chevron.right").font(Design.Font.chevron)
                .frame(width: Size.chevron).padding(.leading, Size.chevronGap - Design.Space.s)
        }
        .accessibilityValue(open ? "expanded" : "collapsed")
    }

    private func choice(_ title: String, _ symbol: String, _ action: PanelAction, chosen: Bool) -> some View {
        row(action, label: title, height: Size.choice) {
            Image(systemName: symbol)
                .font(Design.Font.glyph)
                .foregroundStyle(chosen ? Design.Colour.onAccent : Design.Colour.pillText)
                .frame(width: Size.icon, height: Size.icon)
                .background(Circle().fill(chosen ? Design.Colour.accentFill : Design.Colour.strong))
                .padding(.trailing, Size.iconGap - Design.Space.s)
            Text(title).lineLimit(1)
            Spacer(minLength: 0)
        }
        .accessibilityAddTraits(chosen ? .isSelected : [])
    }

    // MARK: Parts

    private var footer: some View {
        HStack(spacing: 0) {
            row(.settings, label: "Settings") {
                Text("Settings…")
                Spacer()
                note("⌘,", on: .settings)
            }
            Button { model.perform(.more) } label: {
                Image(systemName: state.update == nil ? "ellipsis.circle" : "ellipsis.circle.fill")
                    .font(Design.Font.glyph)
                    .foregroundStyle(state.update == nil ? Design.Colour.dim : Design.Colour.accent)
                    .frame(width: Size.row, height: Size.row)
                    .background(highlight(.more))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .onHover { hover(.more, $0) }
            .accessibilityLabel(state.update.map { "More, \(Brand.name) \($0) is ready to install" } ?? "More")
            .padding(.trailing, Design.Space.xxs)
        }
    }

    /// A picked row's age or value takes the full ink, to stay readable on the highlight.
    private func note(_ text: String, on action: PanelAction) -> some View {
        Text(text).foregroundStyle(model.selected == action ? Design.Colour.pillText : Design.Colour.dim)
    }

    private func highlight(_ action: PanelAction) -> some View {
        RoundedRectangle(cornerRadius: Size.rowRadius)
            .fill(model.selected == action ? Design.Colour.hover : .clear)
    }

    private func hover(_ action: PanelAction, _ inside: Bool) {
        if inside { model.selected = action } else if model.selected == action { model.selected = nil }
    }

    private func row(_ action: PanelAction, label: String, height: CGFloat = Design.Panel.row,
                     @ViewBuilder content: () -> some View) -> some View {
        Button { model.perform(action) } label: {
            HStack(spacing: Design.Space.s) { content() }
                .padding(.horizontal, Size.inset)
                .frame(height: height)
                .background(highlight(action))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hover(action, $0) }
        .accessibilityLabel(label)
    }

    private func button(_ title: String, _ action: PanelAction) -> some View {
        Button(title) { model.perform(action) }
            .buttonStyle(CapsuleButtonStyle(picked: model.selected == action))
            .onHover { hover(action, $0) }
    }
}

/// Oro's push button, in the panel and in Settings: a 24-point capsule.
struct CapsuleButtonStyle: ButtonStyle {
    var filled = false  // with the accent, for the one that fixes what is wrong
    var picked = false  // by the panel's pointer or arrows

    func makeBody(configuration: Configuration) -> some View {
        Face(label: configuration.label, pressed: configuration.isPressed, filled: filled, picked: picked)
    }

    private struct Face: View {
        let label: ButtonStyleConfiguration.Label
        let pressed, filled, picked: Bool
        @Environment(\.isEnabled) private var enabled

        var body: some View {
            label
                .foregroundStyle(filled ? AnyShapeStyle(Design.Colour.onAccent) : AnyShapeStyle(.foreground))
                .lineLimit(1)
                .padding(.horizontal, Design.Panel.buttonInset)
                .frame(height: Design.Panel.button)
                .background {
                    Capsule().fill(filled ? Design.Colour.accentFill : Design.Colour.button)
                        .overlay(Capsule().fill(picked || pressed ? Design.Colour.hover : .clear))
                        .overlay(Capsule().strokeBorder(picked ? Design.Colour.accent : Design.Colour.buttonEdge,
                                                        lineWidth: Design.Size.hairline * (picked ? 3 : 1)))
                }
                .contentShape(Capsule())
                .opacity(enabled ? 1 : Design.Opacity.disabled)
        }
    }
}
