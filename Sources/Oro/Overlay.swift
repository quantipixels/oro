import AppKit
import Combine
import OroCore
import SwiftUI

/// Coalesces audio-tap level samples to match the pill's bar animation cadence,
/// keeping the peak level seen between updates so brief syllables are never lost.
final class LevelMeterThrottle {
    private let lock = NSLock()
    private let interval: TimeInterval
    private let now: () -> TimeInterval
    private var lastEmit: TimeInterval?
    private var peak: CGFloat = 0

    init(
        interval: TimeInterval = Config.Recording.meterInterval,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.interval = interval
        self.now = now
    }

    /// Records `level` from the audio tap thread. Returns the peak level to push
    /// to the UI when `interval` has elapsed, or nil when coalesced.
    func push(_ level: CGFloat) -> CGFloat? {
        lock.withLock { () -> CGFloat? in
            let timestamp = now()
            peak = max(peak, level)
            if let last = lastEmit, timestamp - last < interval {
                return nil
            }
            let emitted = peak
            peak = 0
            lastEmit = timestamp
            return emitted
        }
    }

    /// Resets pacing for a new take so its first buffer updates the meter immediately.
    func reset() {
        lock.withLock {
            lastEmit = nil
            peak = 0
        }
    }
}

extension Hotkey {
    /// The key as its cap shows it: which side it is on is left out.
    var capName: String {
        name.replacingOccurrences(of: "Left ", with: "").replacingOccurrences(of: "Right ", with: "")
    }
}

final class OverlayModel: ObservableObject {
    enum Phase: Equatable {
        case listening
        /// Still listening, on another microphone, named here.
        case switched(String)
        /// Text is waiting for a click in a text field.
        case clickRequest
        case hotkeyPrompt
        case message(Status, String)

        /// What the takes call for.
        static func resting(_ pill: DictationMachine.Pill) -> Phase {
            switch pill {
            case .loading: .message(.writing, "Loading model…")
            case .keeping: .message(.writing, "Keeping dictation…")
            case .writing, .hidden: .message(.writing, "Writing…")
            }
        }

        var glyph: PillGlyph {
            switch self {
            case .listening: .wave
            case .switched: .shortWave
            case .clickRequest: .ibeam
            case .hotkeyPrompt: .exclamation
            case .message(let status, _):
                switch status {
                case .writing, .downloading: .lines
                case .done: .tick
                case .attention, .failed: .exclamation
                }
            }
        }

        var label: String? {
            switch self {
            case .listening: nil
            case .switched(let name): "Now using \(name)"
            case .clickRequest: Config.LateClick.message
            case .hotkeyPrompt: "Press the new hotkey"
            case .message(_, let text): text
            }
        }

        /// The label, with what the esc key cap says in words.
        var spoken: String? {
            switch self {
            case .clickRequest, .hotkeyPrompt: label.map { "\($0) · Esc cancels" }
            default: label
            }
        }

        /// What the menu-bar icon has to say when there is no pill: nothing for good news.
        var problem: String? {
            switch self {
            case .clickRequest: spoken
            case .message(let status, _) where status == .attention || status == .failed: spoken
            default: nil
            }
        }

        var content: PillContent {
            switch self {
            case .listening, .switched: .listening
            case .clickRequest: .clickRequest
            case .hotkeyPrompt: .hotkeyPrompt
            case .message(.downloading, _): .downloading
            case .message(.writing, _):
                .resting(self == .resting(.loading) ? .loading : self == .resting(.keeping) ? .keeping : .writing)
            case .message: .message
            }
        }
    }

    @Published private(set) var phase = Phase.listening
    /// Updated in place without publishing so `OverlayView` doesn't re-diff on every meter tick;
    /// `StrokesView`'s `TimelineView` reads interpolated levels while `moving` is true.
    private(set) var levels = [CGFloat](repeating: 0, count: Stroke.count)
    /// Whether the strokes are on their way somewhere.
    @Published private(set) var moving = false
    @Published var shown = false
    /// The hotkey, as its key cap shows it.
    var keyName = ""
    var clickEnds = Date.distantPast

    private var morph: (from: [Stroke], started: Date) = ([], .distantPast)
    private var earlierLevels = [CGFloat](repeating: 0, count: Stroke.count)
    private var levelsSet = Date.distantPast
    private var still: DispatchWorkItem?

    /// The key cap on the right of the pill.
    var keyCap: String? {
        switch phase {
        case .listening: keyName.isEmpty ? nil : keyName
        case .clickRequest, .hotkeyPrompt: "esc"
        default: nil
        }
    }

    /// The strokes as they are at `now`.
    func strokes(at now: Date) -> [Stroke] {
        let t = now.timeIntervalSince(levelsSet) / Design.Motion.level
        let heard = zip(earlierLevels, levels).map { $0 + ($1 - $0) * CGFloat(min(1, max(0, t))) }
        let target = Stroke.strokes(phase.glyph, levels: heard)
        let progress = now.timeIntervalSince(morph.started) / Design.Motion.morph
        return progress >= 1 ? target : Stroke.between(morph.from, target, progress)
    }

    /// Changes what the pill says. Strokes already on screen move from where they are.
    func show(_ new: Phase, now: Date = Date()) {
        let wasListening = phase.content == .listening
        if new.glyph != phase.glyph {
            morph = shown ? (strokes(at: now), now) : ([], .distantPast)
            if shown { keepMoving(for: Design.Motion.morph) }
        }
        if new.content == .listening && !(wasListening && shown) {
            levels = levels.map { _ in 0 }
            earlierLevels = levels
        }
        phase = new
    }

    /// Adds a level to the wave without broadcasting `objectWillChange` on every meter tick.
    func push(_ level: CGFloat, now: Date = Date()) {
        guard shown, !(level == levels.last && levels.allSatisfy { $0 == level }) else { return }
        let t = CGFloat(min(1, max(0, now.timeIntervalSince(levelsSet) / Design.Motion.level)))
        for i in levels.indices {
            earlierLevels[i] += (levels[i] - earlierLevels[i]) * t
        }
        levelsSet = now
        levels.removeFirst()
        levels.append(level)
        keepMoving(for: max(Design.Motion.level, morph.started.addingTimeInterval(Design.Motion.morph).timeIntervalSince(now)))
    }

    private func keepMoving(for seconds: TimeInterval) {
        still?.cancel()
        if !moving { moving = true }
        let work = DispatchWorkItem { [weak self] in self?.moving = false }
        still = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }
}

struct OverlayView: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        HStack(spacing: Design.Space.pill) {
            StrokesView(model: model)
            if let label = model.phase.label {
                Text(label).lineLimit(1)
            }
            if let cap = model.keyCap {
                KeyCap(name: cap, pressed: model.phase == .listening)
            }
        }
        .font(Design.Font.pill)
        .foregroundStyle(Design.Colour.pillText)
        .padding(.horizontal, Design.Space.l)
        .frame(height: Design.Size.pillHeight)
        .background {
            ZStack {
                SurfaceGlass(shape: Capsule(), fill: Design.Colour.pillFill, opaque: Design.Colour.pillOpaque)
                Capsule().strokeBorder(Design.Colour.rim, lineWidth: Design.Size.rim)
                Capsule().inset(by: -Design.Size.hairline).strokeBorder(Design.Colour.hairline, lineWidth: Design.Size.hairline)
                if model.phase == .clickRequest { ClickRim(model: model) }
            }
        }
        .background {
            // Both were blurred beforehand; the glow only fades in and out.
            ZStack {
                shadow(Design.Shadow.under(dark: scheme == .dark))
                    .opacity(model.phase.content == .listening ? 0 : 1)
                shadow(Design.Shadow.glow(dark: scheme == .dark))
                    .opacity(model.phase.content == .listening ? 1 : 0)
            }
            .animation(.easeOut(duration: Design.Motion.morph), value: model.phase.content == .listening)
        }
        .padding(Design.Motion.glowRoom)  // room for the shadow to fade out before the window edge
        .fixedSize()
    }

    private func shadow(_ image: NSImage) -> some View {
        Image(nsImage: image)
            .resizable(capInsets: EdgeInsets(top: 0, leading: Design.Shadow.cap, bottom: 0, trailing: Design.Shadow.cap),
                       resizingMode: .stretch)
            .padding(-Design.Motion.glowRoom)
    }
}

/// The strokes, drawn in one canvas.
private struct StrokesView: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let glyph = model.phase.glyph
        let paused = PillMotion.paused(shown: model.shown, reduceMotion: reduceMotion, moving: model.moving, glyph: glyph)
        Color.clear
            .frame(width: Design.Glyph.width(glyph), height: Design.Glyph.waveHeight)
            .overlay {
                TimelineView(.animation(minimumInterval: Design.Motion.frame, paused: paused)) { timeline in
                    // Paused, the time it gives is stale: draw where everything ends up.
                    let now = paused ? Date.distantFuture : timeline.date
                    Canvas { context, size in
                        context.translateBy(x: size.width / 2, y: size.height / 2)
                        let inks = Design.Colour.inks.map { $0.resolve(in: context.environment) }
                        for (i, stroke) in model.strokes(at: now).enumerated() where stroke.opacity > 0 {
                            var path = Path()
                            path.move(to: stroke.a)
                            path.addLine(to: stroke.m)
                            path.addLine(to: stroke.b)
                            let lit = glyph == .lines && !paused
                                ? Stroke.lit(line: i * Design.Glyph.lines.count / Stroke.count, at: now.timeIntervalSinceReferenceDate) : 1
                            context.stroke(path, with: .color(Design.Colour.mix(inks, stroke.ink, opacity: stroke.opacity * lit)),
                                           style: StrokeStyle(lineWidth: stroke.width, lineCap: .round, lineJoin: .round))
                        }
                    }
                    .frame(width: Design.Glyph.canvas.width, height: Design.Glyph.canvas.height)
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Listening")
            .accessibilityHidden(model.phase != .listening)
    }
}

struct KeyCap: View {
    let name: String
    /// The hotkey is held down while listening; a key still to press stands up.
    let pressed: Bool

    var body: some View {
        Text(name)
            .font(name == "esc" ? Design.Font.escCap : Design.Font.keyCap)
            .lineLimit(1)
            .padding(.horizontal, Design.Space.keyCap)
            .frame(minWidth: Design.Size.keyCap.width, minHeight: Design.Size.keyCap.height)
            .background {
                let shape = RoundedRectangle(cornerRadius: Design.Size.keyCapRadius)
                shape.fill(pressed ? Design.Colour.keyCap : Design.Colour.keyCapRaised)
                    .overlay(shape.strokeBorder(pressed ? Design.Colour.keyCapEdge : Design.Colour.keyCapRaisedEdge, lineWidth: 1))
            }
    }
}

/// The accent rim of the click request, which runs down as its time does.
private struct ClickRim: View {
    @ObservedObject var model: OverlayModel
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let paused = !model.shown || reduceMotion
        TimelineView(.animation(minimumInterval: Design.Motion.rimFrame, paused: paused)) { timeline in
            let left = reduceMotion ? 1 : PillMotion.remaining(until: model.clickEnds, at: timeline.date, of: Config.LateClick.window)
            FromTopCentre().trim(from: 0, to: left)
                .stroke(Design.Colour.accent, style: StrokeStyle(lineWidth: Design.Size.accentRim, lineCap: .round))
                .padding(Design.Size.accentRim / 2)
        }
    }

    /// A capsule outline that starts at the top's middle and goes clockwise.
    private struct FromTopCentre: Shape {
        func path(in rect: CGRect) -> Path {
            let r = rect.height / 2
            var path = Path()
            path.move(to: CGPoint(x: rect.midX, y: rect.minY))
            path.addArc(center: CGPoint(x: rect.maxX - r, y: rect.midY), radius: r,
                        startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            path.addArc(center: CGPoint(x: rect.minX + r, y: rect.midY), radius: r,
                        startAngle: .degrees(90), endAngle: .degrees(270), clockwise: false)
            path.closeSubpath()
            return path
        }
    }
}

/// Where the pill is drawn. Tests stand in for it, with no window.
protocol PillScreen: AnyObject {
    /// Puts the pill up, or changes its size where it is.
    func present()
    func dismiss()
}

/// What the pill says, whether or not it is drawn: with the overlay switched off, Escape, the
/// timers and the menu-bar icon still go by it.
final class Overlay {
    let model: OverlayModel
    private let screen: PillScreen
    /// What the pill says; nil when it has nothing to.
    private(set) var saying: OverlayModel.Phase?
    /// "Show floating overlay". Off, only the hotkey prompt is drawn.
    var enabled = true {
        didSet {
            guard enabled != oldValue else { return }
            draw()
            changed()
        }
    }
    var changed: () -> Void = {}
    /// Reads a new message to VoiceOver.
    var announce: (String) -> Void = { text in
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }

    init(model: OverlayModel = OverlayModel(), screen: PillScreen? = nil) {
        self.model = model
        self.screen = screen ?? PillPanel(model: model)
    }

    var content: PillContent { saying?.content ?? .hidden }
    var problem: String? { enabled ? nil : saying?.problem }

    func show(_ phase: OverlayModel.Phase) {
        guard saying != phase || phase == .listening else { return }
        // Download progress is said once, not at every percent.
        if let text = phase.spoken, !(phase.content == .downloading && content == .downloading) { announce(text) }
        saying = phase
        draw()
        changed()
    }

    func hide() {
        saying = nil
        draw()
        changed()
    }

    private func draw() {
        if let saying, enabled || saying == .hotkeyPrompt {
            model.show(saying)
            screen.present()
            if !model.shown { model.shown = true }
        } else {
            // Told nothing while hidden: each thing it is told redraws it.
            if model.shown { model.shown = false }
            screen.dismiss()
        }
    }
}

/// A pill at the bottom of the screen that never takes focus or clicks.
final class PillPanel: PillScreen {
    private let model: OverlayModel
    /// Made when the pill comes up and dropped once it has gone, so none is kept for the life of the app.
    private(set) var panel: NSPanel?

    init(model: OverlayModel) { self.model = model }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false   // the view draws its own
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.contentView = NSHostingView(rootView: OverlayView(model: model))
        self.panel = panel
        return panel
    }

    func present() {
        // The screen you are working on: the one under the pointer.
        let pointer = NSEvent.mouseLocation
        guard let screen = (NSScreen.screens.first { NSMouseInRect(pointer, $0.frame, false) }
            ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame else { return }
        let panel = self.panel ?? makePanel()
        // Measured in its window: a detached view can still give the size of what it last showed.
        guard let host = panel.contentView else { return }
        host.layoutSubtreeIfNeeded()
        let size = host.fittingSize
        // The view's padding holds the shadow, so the pill itself sits at the inset.
        let frame = NSRect(x: screen.midX - size.width / 2, y: screen.minY + Design.Space.screenInset - Design.Motion.glowRoom,
                           width: size.width, height: size.height)
        dismissGeneration += 1
        if panel.isVisible && panel.alphaValue > 0 {
            panel.setFrame(frame, display: true)
        } else {
            panel.setFrame(lowered(frame), display: true)
            panel.alphaValue = 0
        }
        // Every time: a panel that says it is visible may have lost its place in the window server's order.
        panel.orderFrontRegardless()
        animate(panel, to: frame, alpha: 1)
    }

    /// Sinks the pill back the way it came, unless it is shown again first.
    func dismiss() {
        guard let panel else { return }
        dismissGeneration += 1
        let generation = dismissGeneration
        guard panel.isVisible else { return tearDown() }
        animate(panel, to: lowered(panel.frame), alpha: 0) { [weak self] in
            guard let self, generation == dismissGeneration else { return }
            tearDown()
        }
    }

    private func tearDown() {
        panel?.orderOut(nil)
        panel?.contentView = nil
        panel = nil
    }

    /// Moves on with each show and dismissal, so only the latest dismissal takes the panel down.
    private var dismissGeneration = 0

    private func lowered(_ frame: NSRect) -> NSRect {
        NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? frame : frame.offsetBy(dx: 0, dy: -Design.Motion.rise)
    }

    private func animate(_ panel: NSPanel, to frame: NSRect, alpha: CGFloat, done: (() -> Void)? = nil) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = Design.Motion.appear
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            panel.animator().setFrame(frame, display: true)
            panel.animator().alphaValue = alpha
        } completionHandler: { done?() }
    }
}
