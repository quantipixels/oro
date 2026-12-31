import AppKit
import OroMac
import SwiftUI

/// Pictures of every state of the menu-bar panel, for `--render-settings`, made like the pill's:
/// no window, sample words and microphones, and the glass's fill alone over a smooth backdrop.
@MainActor
enum PanelPictures {
    static func write(to folder: URL) throws {
        for (name, state, open) in states() {
            for dark in [false, true] {
                for bright in [true, false] {
                    let view = PanelView(model: PanelModel(state: state, open: open))
                        .padding(36)
                        .frame(width: 400, height: 640, alignment: .top)
                        .background(Design.Colour.backdrop(bright: bright))
                        .environment(\.colorScheme, dark ? .dark : .light)
                        .environment(\.offscreen, true)
                    let file = "panel-\(name)-\(dark ? "dark" : "light")-on-\(bright ? "bright" : "dark").png"
                    try save(view, dark: dark, to: folder.appendingPathComponent(file))
                }
            }
        }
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

    private static func states() -> [(String, PanelState, PanelState.Picker?)] {
        let now = Calendar.current.date(bySettingHour: 8, minute: 0, second: 0, of: Date())!
        let said: [(Double, String)] = [
            (3, "Can you move the pricing review to Friday? I’d like finance in the room before we commit to anything."),
            (26, "The export fails when the file name has a slash in it."),
            (51, "Add PostgreSQL to the word list so it stops writing it as postgres."),
            (63, "Thanks for the quick turnaround. I’ll read it tonight."),
            (110, "Remind me to book the train before Wednesday."),
        ]
        var recent = PanelState(header: .hint(verb: "Hold", key: "right ⌥"),
                                entries: said.map { HistoryEntry(text: $0.1, date: now.addingTimeInterval(-$0.0 * 60)) }, now: now)
        recent.inputs = [AudioInput(id: "built-in", device: 1, name: "MacBook Pro Microphone", kind: .builtIn),
                         AudioInput(id: "pods", device: 2, name: "AirPods Pro", kind: .bluetooth),
                         AudioInput(id: "display", device: 3, name: "Studio Display", kind: .display)]
        recent.defaultInput = 2
        recent.models = [.v3, .v2]
        recent.version = "0.0.15"
        var first = recent
        first.entries = []
        var paste = recent, hear = recent, loading = recent, update = recent
        paste.header = PanelState.header(micAllowed: true, accessibility: .notAllowed, ready: true, status: "", mode: .hold, key: "")
        hear.header = PanelState.header(micAllowed: false, accessibility: .working, ready: true, status: "", mode: .hold, key: "")
        loading.header = .status("Loading Parakeet v3…")
        update.update = "0.0.16"
        return [("recent", recent, nil), ("mic", recent, .microphones), ("permission", paste, nil), ("first", first, nil),
                ("microphone-off", hear, nil), ("models", recent, .models), ("loading", loading, nil), ("update", update, nil)]
    }
}
