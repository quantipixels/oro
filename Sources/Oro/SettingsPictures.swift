import AppKit
import CoreAudio
import OroMac
import SwiftUI

/// Pictures of each Settings page, for `--render-settings`, in real windows far off screen so
/// native controls draw. Sample words and microphones: no app, microphone or saved setting.
@MainActor
enum SettingsPictures {
    /// Draws as the front window would, and stays where it is put.
    private final class Window: NSWindow {
        override var isKeyWindow: Bool { true }
        override var isMainWindow: Bool { true }
        // AppKit's own names for "draw the controls as the front window does".
        @objc func _hasKeyAppearance() -> Bool { true }
        @objc func _hasActiveAppearance() -> Bool { true }
        // Without these a switch that is on draws grey.
        @objc func hasKeyAppearance() -> Bool { true }
        @objc func hasMainAppearance() -> Bool { true }
        @objc func _hasMainAppearance() -> Bool { true }
        @objc func _hasActiveControls() -> Bool { true }
        @objc func _hasActiveAppearanceIgnoringKeyFocus() -> Bool { true }
        override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
    }

    /// A list marks its row in the accent only once its window has become key, which this one never does.
    private static func emphasize(_ view: NSView, _ focused: Bool) {
        (view as? NSTableRowView)?.isEmphasized = focused
        view.subviews.forEach { emphasize($0, focused) }
    }

    /// The page's scroll view, not the sidebar's list.
    static func pageScroll(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView, !(scroll.documentView is NSTableView) { return scroll }
        return view.subviews.lazy.compactMap { pageScroll(in: $0) }.first
    }

    /// Scrolls `part` of the way down: 0 is the top, 1 the end.
    static func scroll(_ scroll: NSScrollView, to part: CGFloat) {
        let clip = scroll.contentView
        func limit(_ y: CGFloat) -> CGFloat {
            clip.constrainBoundsRect(NSRect(origin: NSPoint(x: 0, y: y), size: clip.bounds.size)).minY
        }
        let top = limit(-100_000), end = limit(100_000)
        clip.scroll(to: NSPoint(x: 0, y: top + (end - top) * part))
        scroll.reflectScrolledClipView(clip)
    }

    private static func sample(_ settings: Settings, _ hardware: AudioHardware) -> SettingsSession {
        SettingsSession(settings: settings, test: LevelTest(), news: DeviceNews { _ in }, hardware: hardware,
                        permissionsShown: { _ in }, allAllowed: { true })
    }

    static func write(to folder: URL) async throws {
        let suite = "oro-pictures"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        defer { defaults.removePersistentDomain(forName: suite) }
        let icon = FileManager.default.temporaryDirectory.appendingPathComponent("\(suite)-\(UUID()).png")
        try Brand.writeIcon(to: icon)
        NSApp.applicationIconImage = NSImage(contentsOf: icon)
        try FileManager.default.removeItem(at: icon)

        let settings = Settings(defaults: defaults, saving: false)
        settings.status = "Ready"
        settings.state = .done
        let hardware = AudioHardware(inputs: {
            [AudioInput(id: "built-in", device: 1, name: "MacBook Pro Microphone", kind: .builtIn),
             AudioInput(id: "pods", device: 2, name: "AirPods Pro", kind: .bluetooth),
             AudioInput(id: "display", device: 3, name: "Studio Display", kind: .display)]
        }, defaultInput: { 2 })
        // Enough microphones to scroll the page.
        let crowd = AudioHardware(inputs: {
            (1...14).map { AudioInput(id: "\($0)", device: AudioDeviceID($0), name: "Microphone \($0)", kind: .other) }
        }, defaultInput: { 1 })
        let (session, long) = (sample(settings, hardware), sample(settings, crowd))
        let allowed = PermissionFacts(microphone: .authorized, accessibility: .working, notice: nil)
        let missing = PermissionFacts(microphone: .authorized, accessibility: .notAllowed, notice: nil)
        // Each picture's page, what it says of the permissions, and how far down a long list it is.
        let pages: [(String, SettingsPage, PermissionFacts, CGFloat?)] = [
            ("general", .general, allowed, nil), ("general-unfocused", .general, allowed, nil), ("audio", .audio, allowed, nil),
            ("audio-middle", .audio, allowed, 0.5), ("audio-end", .audio, allowed, 1),
            ("model", .model, allowed, nil), ("permissions", .permissions, allowed, nil),
            ("missing", .permissions, missing, nil), ("about", .about, allowed, nil),
        ]
        session.open(nil)
        long.open(nil)
        defer {
            session.close()
            long.close()
        }
        for (name, page, facts, down) in pages {
            for dark in [false, true] {
                settings.page = page
                var view = SettingsView(updater: Updater(), permissions: Permissions(), session: down == nil ? session : long)
                view.pretend = facts
                view.downloaded = { !$0.isCohere }
                let window = Window(contentViewController: NSHostingController(rootView: view.environment(\.controlActiveState, .key)))
                window.titlebarAppearsTransparent = true
                window.styleMask.insert(.fullSizeContentView)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                SettingsView.dress(window)
                window.setFrameOrigin(NSPoint(x: -10_000, y: -10_000))
                window.orderFront(nil)
                try await Task.sleep(for: .seconds(1))  // lets the window lay itself out
                let content = window.contentView!.superview!
                if let down, let page = pageScroll(in: content) {
                    scroll(page, to: down)
                    try await Task.sleep(for: .seconds(0.3))
                }
                emphasize(content, !name.hasSuffix("unfocused"))  // unfocused: another view has the keys
                let bitmap = content.bitmapImageRepForCachingDisplay(in: content.bounds)!
                content.cacheDisplay(in: content.bounds, to: bitmap)
                let file = folder.appendingPathComponent("settings-\(name)-\(dark ? "dark" : "light").png")
                try bitmap.representation(using: .png, properties: [:])!.write(to: file)
                print("\(file.path) \(window.frame.size)")
                window.close()
            }
        }
    }
}
