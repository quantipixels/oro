import AppKit
import SwiftUI

/// Oro's titled windows. A window is kept only while it is open; closing it keeps where it
/// was, so the next one opens in the same place.
@MainActor
final class Windows: NSObject, NSWindowDelegate {
    private var open: [String: (window: NSWindow, closed: () -> Void)] = [:]
    private var frames: [String: NSRect] = [:]

    /// The window titled `title`, made from `view` if none is open. `closed` runs as it closes,
    /// `dress` changes a new window before it is placed, and `bridging` hands it the view's toolbar.
    func window<V: View>(_ title: String, bridging: NSHostingSceneBridgingOptions = [], closed: @escaping () -> Void = {},
                         dress: (NSWindow) -> Void = { _ in }, _ view: () -> V) -> NSWindow {
        if let window = open[title]?.window { return window }
        let host = NSHostingController(rootView: view())
        if !bridging.isEmpty { host.sceneBridgingOptions = bridging }
        let window = NSWindow(contentViewController: host)
        window.title = title
        // The content runs under a clear title bar.
        window.titlebarAppearsTransparent = true
        window.styleMask.insert(.fullSizeContentView)
        window.isReleasedWhenClosed = false
        dress(window)
        // A screen may have been unplugged since.
        if let frame = frames[title], NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
            window.setFrame(frame, display: false)
        } else {
            window.center()
        }
        window.delegate = self
        open[title] = (window, closed)
        return window
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, let entry = open[window.title],
              entry.window === window else { return }
        frames[window.title] = window.frame
        open[window.title] = nil
        entry.closed()
        DispatchQueue.main.async { _ = window }  // not freed while its close is still running
    }
}
