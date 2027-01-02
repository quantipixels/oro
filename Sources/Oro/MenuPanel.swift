import AppKit
import Combine
import OroMac
import SwiftUI

/// The open panel: what it says, which list is open and what is picked.
final class PanelModel: ObservableObject {
    @Published var state: PanelState
    @Published private(set) var open: PanelState.Picker?
    /// The row under the pointer or picked with the keys.
    @Published var selected: PanelAction?
    private let act: (PanelAction) -> Void

    init(state: PanelState, open: PanelState.Picker? = nil, act: @escaping (PanelAction) -> Void = { _ in }) {
        self.state = state
        self.open = open
        self.act = act
    }

    func perform(_ action: PanelAction) {
        switch action {
        case .microphones: open = open == .microphones ? nil : .microphones
        case .models: open = open == .models ? nil : .models
        default: act(action)
        }
    }

    /// Returns whether the key was the panel's.
    func key(_ code: UInt16, characters: String, command: Bool, shift: Bool) -> Bool {
        if command {
            guard let action = ["," : PanelAction.settings, "y": .showAll, "q": .quit, "w": .close][characters] else { return false }
            perform(action)
            return true
        }
        switch code {
        case 53: perform(.close)
        case 125: move(1)                    // down
        case 126: move(-1)                   // up
        case 48: move(shift ? -1 : 1)        // tab
        case 36, 76, 49: selected.map(perform)  // return, enter, space
        default: return false
        }
        return true
    }

    private func move(_ step: Int) {
        let actions = state.actions(open: open)
        guard let at = selected.flatMap(actions.firstIndex(of:)) else {
            selected = step > 0 ? actions.first : actions.last
            return
        }
        selected = actions[(at + step + actions.count) % actions.count]
    }
}

/// Where the panel is drawn. Tests stand in for it, with no window.
protocol PanelScreen: AnyObject {
    func present(_ model: PanelModel)
    /// Lets the window and its view go.
    func dismiss()
}

/// Opens and closes the panel. Nothing of it is kept, listens or runs while it is closed.
final class MenuPanel {
    private let screen: PanelScreen
    /// Starts and stops the news of microphones coming and going.
    private let listen: (Bool) -> Void
    private var model: PanelModel?
    private var watcher: AnyCancellable?

    init(screen: PanelScreen, listen: @escaping (Bool) -> Void = AudioHardware.listen) {
        self.screen = screen
        self.listen = listen
    }

    var isOpen: Bool { model != nil }

    /// `read` gives what to say, again each time `changes` fires.
    func open(changes: AnyPublisher<Void, Never>, read: @escaping () -> PanelState, act: @escaping (PanelAction) -> Void) {
        close()
        let model = PanelModel(state: read(), act: act)
        self.model = model
        listen(true)
        // Async, as `objectWillChange` comes before the change.
        watcher = changes.merge(with: NotificationCenter.default.publisher(for: AudioHardware.changed).map { _ in })
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak model] in
                guard let self, self.isOpen, let model else { return }
                model.state = read()
            }
        screen.present(model)
    }

    /// Returns whether it was open.
    @discardableResult
    func close() -> Bool {
        guard isOpen else { return false }
        watcher = nil
        model = nil
        listen(false)
        screen.dismiss()
        return true
    }

    /// The hotkey closes the panel before the take looks for where its text goes.
    /// With no hold delay a press comes without a touch, so both close it.
    func close(before hotkeys: HotkeyListener, touched: @escaping () -> Void, pressed: @escaping () -> Void) {
        hotkeys.onTouch = { [weak self] in
            self?.close()
            touched()
        }
        hotkeys.onPress = { [weak self] in
            self?.close()
            pressed()
        }
    }
}

/// A panel under the menu-bar icon that takes keys without making Oro the app in front.
@MainActor
final class PanelWindow: PanelScreen {
    /// The menu-bar icon's place on screen.
    var anchor: () -> NSRect? = { nil }
    /// A click elsewhere, or another app coming forward.
    var clickedAway: () -> Void = {}
    private var panel: KeyPanel?
    private var menu: NSMenu?
    private var monitors: [Any] = []
    private var watchers: Set<AnyCancellable> = []

    nonisolated init() {}

    nonisolated func present(_ model: PanelModel) { MainActor.assumeIsolated { show(model) } }
    nonisolated func dismiss() { MainActor.assumeIsolated { hide() } }

    private func show(_ model: PanelModel) {
        let panel = KeyPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false   // the view draws its own
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.isReleasedWhenClosed = false
        panel.title = Brand.name  // VoiceOver's name for it
        panel.key = { [weak model] event in
            model?.key(event.keyCode, characters: event.charactersIgnoringModifiers ?? "",
                       command: event.modifierFlags.contains(.command), shift: event.modifierFlags.contains(.shift)) ?? false
        }
        let host = FirstClickView(rootView: AnyView(PanelView(model: model)
            .padding(.horizontal, Design.Panel.side)
            .padding(.top, Design.Panel.below)
            .padding(.bottom, Design.Panel.bottom)))
        panel.contentView = host
        self.panel = panel
        place()
        panel.makeKeyAndOrderFront(nil)
        model.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] in self?.place() }.store(in: &watchers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didActivateApplicationNotification)
            .sink { [weak self] _ in self?.clickedAway() }.store(in: &watchers)
        let clicks: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        let other = NSEvent.addGlobalMonitorForEvents(matching: clicks) { [weak self] _ in
            MainActor.assumeIsolated { self?.clicked(inPanel: false) }
        }
        let ours = NSEvent.addLocalMonitorForEvents(matching: clicks) { [weak self] event in
            // The More menu's clicks are its own.
            MainActor.assumeIsolated { if self?.menu == nil { self?.clicked(inPanel: event.window === self?.panel) } }
            return event
        }
        monitors = [other, ours].compactMap { $0 }
    }

    /// The icon's own clicks are left to it; the window's clear edge counts as elsewhere.
    private func clicked(inPanel: Bool) {
        let pointer = NSEvent.mouseLocation
        if anchor()?.contains(pointer) == true { return }
        if inPanel, let frame = panel?.frame, Self.surface(in: frame).contains(pointer) { return }
        clickedAway()
    }

    private func hide() {
        menu?.cancelTracking()
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        watchers = []
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    private func place() {
        guard let panel, let host = panel.contentView, let icon = anchor() else { return }
        host.layoutSubtreeIfNeeded()
        let screen = NSScreen.screens.first { $0.frame.intersects(icon) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        panel.setFrame(Self.frame(size: host.fittingSize, under: icon, on: visible), display: true)
    }

    /// The window's frame: the panel centred under `icon` and kept on its screen.
    nonisolated static func frame(size: CGSize, under icon: NSRect, on visible: NSRect) -> NSRect {
        let margin = Design.Panel.screenMargin, width = Design.Panel.width
        let left = max(visible.minX + margin, min(icon.midX - width / 2, visible.maxX - margin - width))
        return NSRect(x: left - Design.Panel.side, y: icon.minY - size.height, width: size.width, height: size.height)
    }

    /// The part of the window that is the panel.
    nonisolated static func surface(in frame: NSRect) -> NSRect {
        NSRect(x: frame.minX + Design.Panel.side, y: frame.minY + Design.Panel.bottom,
               width: frame.width - 2 * Design.Panel.side, height: frame.height - Design.Panel.bottom - Design.Panel.below)
    }

    /// The More menu, by the panel's lower right corner. Returns when it closes.
    func popUp(_ items: [PanelState.MoreItem], act: @escaping (PanelAction) -> Void) {
        guard let panel else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            guard item != .line else {
                menu.addItem(.separator())
                continue
            }
            let entry = ActionItem(title: item.title, action: #selector(ActionItem.run), keyEquivalent: item.action == .quit ? "q" : "")
            entry.target = entry
            entry.isEnabled = item.action != nil
            entry.chosen = { item.action.map(act) }
            menu.addItem(entry)
        }
        self.menu = menu
        let surface = Self.surface(in: panel.frame)
        menu.popUp(positioning: nil, at: NSPoint(x: surface.maxX - Design.Panel.header, y: surface.minY + Design.Panel.padding), in: nil)
        self.menu = nil
    }
}

private final class ActionItem: NSMenuItem {
    var chosen: () -> Void = {}
    @objc func run() { chosen() }
}

private final class KeyPanel: NSPanel {
    var key: (NSEvent) -> Bool = { _ in false }
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, key(event) { return }
        super.sendEvent(event)
    }
}

/// Buttons work on the first click, though Oro is not the app in front.
private final class FirstClickView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Paste Again, once its window or panel has closed. It waits for focus to leave Oro, then hands the
/// text to the box in front, reporting as a late click's paste does. Told which app Oro went back to,
/// it waits for a box in that app and takes no other. With no box in time, the paster keeps the text
/// on the clipboard.
enum PasteAgain {
    struct Steps {
        var own = ProcessInfo.processInfo.processIdentifier
        var now: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
        var read: (@escaping (Focus?) -> Void) -> Void = { Focus.read(now: true, Focus.current, then: $0) }
        var later: (@escaping () -> Void) -> Void = { work in
            DispatchQueue.main.asyncAfter(deadline: .now() + Config.PasteAgain.every) { work() }
        }
    }

    static func run(_ steps: Steps = Steps(), to expected: pid_t? = nil, deliver: @escaping (Focus?) -> Void) {
        let start = steps.now()
        look(steps, to: expected, settledAt: start + Config.PasteAgain.settled, until: start + Config.PasteAgain.wait, deliver: deliver)
    }

    private static func look(_ steps: Steps, to expected: pid_t?, settledAt: TimeInterval, until: TimeInterval, deliver: @escaping (Focus?) -> Void) {
        steps.read { found in
            let now = steps.now()
            let settled = now >= settledAt
            if let found, found.app != steps.own, !found.isFinderDesktop {
                let matchesApp = expected.map { found.app == $0 } ?? true
                if matchesApp {
                    if found.secure == .yes {
                        return deliver(found)
                    }
                    // On nil or fallback reads, wait up to `Config.PasteAgain.settled` for cold Electron to expose an editable element.
                    if found.editable && !found.isFallback {
                        return deliver(found)
                    }
                    if settled && (expected == nil || found.isFallback || found.editable) {
                        return deliver(found)
                    }
                }
            }
            guard now < until else {
                // If timed out on a fallback/non-editable target matching expected app, let Paster decide.
                if let found, found.app != steps.own, !found.isFinderDesktop,
                   expected.map({ found.app == $0 }) ?? true {
                    return deliver(found)
                }
                return deliver(nil)
            }
            steps.later { look(steps, to: expected, settledAt: settledAt, until: until, deliver: deliver) }
        }
    }
}
