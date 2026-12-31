import SwiftUI

/// A heading, a box of rows and a note under it: what every Settings page is made of.
struct SettingsGroup<Content: View>: View {
    var title: String?
    var footer: String?
    @ViewBuilder var content: Content
    private typealias Size = Design.Prefs

    var body: some View {
        VStack(alignment: .leading, spacing: Design.Space.s) {
            if let title {
                Text(title).font(Design.Font.panelTitle)
                    .padding(.horizontal, Size.rowSide).padding(.top, Design.Space.xs)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(spacing: 0) { content }
                .background(RoundedRectangle(cornerRadius: Size.groupRadius).fill(Design.Colour.group))
                .overlay(RoundedRectangle(cornerRadius: Size.groupRadius)
                    .strokeBorder(Design.Colour.groupEdge, lineWidth: Design.Size.hairline * 2))
            if let footer, !footer.isEmpty {
                SettingsNote(footer).padding(.horizontal, Size.rowSide)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The line between two rows of a group.
struct SettingsLine: View {
    var body: some View {
        Design.Colour.divider.frame(height: Design.Panel.divider).padding(.horizontal, Design.Prefs.rowSide)
    }
}

struct SettingsNote: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(Design.Font.panelNote).foregroundStyle(Design.Colour.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A title, a note under it and a control at the end. The control carries its own name for
/// VoiceOver, hidden from sight.
struct SettingsRow<Control: View>: View {
    let title: String
    var note: String?
    @ViewBuilder var control: Control

    var body: some View {
        HStack(spacing: Design.Space.m) {
            VStack(alignment: .leading, spacing: 0) {
                Text(title)
                if let note { SettingsNote(note) }
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            control
        }
        .settingsRow()
    }
}

extension View {
    func settingsRow() -> some View {
        padding(.vertical, Design.Prefs.rowPadding).padding(.horizontal, Design.Prefs.rowSide)
            .frame(minHeight: Design.Prefs.row)
    }
}

/// A switch with its title and note.
struct SettingsSwitch: View {
    let title: String
    var note: String?
    @Binding var isOn: Bool

    var body: some View {
        SettingsRow(title: title, note: note) {
            Toggle(title, isOn: $isOn).toggleStyle(.switch).controlSize(.small).labelsHidden()
                .accessibilityHint(note ?? "")
        }
    }
}

/// The tick at the front of a row that is picked from a list, or its room.
struct SettingsTick: View {
    let on: Bool

    var body: some View {
        Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(Design.Colour.settingsAccent)
            .opacity(on ? 1 : 0)
            .frame(width: Design.Prefs.tick)
            .accessibilityHidden(!on)
            .accessibilityLabel("In use")
    }
}
