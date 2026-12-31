import AppKit
import SwiftUI

/// Pictures of every pill state, for `--render-settings`: each in light and dark, over a bright and a
/// dark backdrop, and all of them on one sheet. No window is opened. The system's live blur can't be
/// drawn offscreen, so the glass is its fill alone over a smooth backdrop, which a blur leaves as it is.
@MainActor
enum PillPictures {
    private static let states: [(name: String, phase: OverlayModel.Phase)] = [
        ("listening", .listening),
        ("microphone-changed", .switched("USB Microphone")),
        ("writing", .resting(.writing)),
        ("downloading", .message(.downloading, "Downloading model… 40%")),
        ("pasted", .message(.done, "Pasted")),
        ("click-to-paste", .clickRequest),
        ("new-hotkey", .hotkeyPrompt),
        ("error", .message(.attention, "Didn't hear anything")),
        ("failed", .message(.failed, "Couldn't write that. Try again.")),
    ]
    private static let looks: [(dark: Bool, bright: Bool)] = [(false, true), (false, false), (true, true), (true, false)]

    static func write(to folder: URL) throws {
        for state in states {
            for look in looks {
                let name = "pill-\(state.name)-\(look.dark ? "dark" : "light")-on-\(look.bright ? "bright" : "dark").png"
                try save(picture(state.phase, look), dark: look.dark, to: folder.appendingPathComponent(name))
            }
        }
        let sheet = VStack(spacing: 0) {
            ForEach(states.indices, id: \.self) { row in
                HStack(spacing: 0) {
                    ForEach(looks.indices, id: \.self) { picture(states[row].phase, looks[$0]) }
                }
            }
        }
        try save(sheet, dark: false, to: folder.appendingPathComponent("pill-sheet.png"))
    }

    private static func picture(_ phase: OverlayModel.Phase, _ look: (dark: Bool, bright: Bool)) -> some View {
        let model = OverlayModel()
        model.keyName = "⌥"
        model.show(phase)
        // Fixed sample levels: the heights the design is drawn at.
        model.shown = true
        for _ in 0..<Stroke.count { model.push(0.5, now: .distantPast) }
        model.shown = false  // standing still
        model.clickEnds = Date().addingTimeInterval(Config.LateClick.window * 0.82)  // some of its time gone
        return OverlayView(model: model)
            .frame(width: Design.Size.picture.width, height: Design.Size.picture.height)
            .background(Design.Colour.backdrop(bright: look.bright))
            .environment(\.colorScheme, look.dark ? .dark : .light)
            .environment(\.offscreen, true)
    }

    private static func save(_ view: some View, dark: Bool, to file: URL) throws {
        var image: CGImage?
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            MainActor.assumeIsolated {
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                image = renderer.cgImage
            }
        }
        guard let image, let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: file)
        print(file.path)
    }
}
