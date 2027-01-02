import AppKit
import Combine
import CoreAudio
import OroMac

/// The panel and Settings both want news of microphones, so CoreAudio is told only by the
/// first to ask and the last to leave.
final class DeviceNews {
    private var listeners = 0
    private let listen: (Bool) -> Void

    init(listen: @escaping (Bool) -> Void = AudioHardware.listen) { self.listen = listen }

    func set(_ on: Bool) {
        listeners += on ? 1 : -1
        if listeners == (on ? 1 : 0) { listen(on) }
    }
}

/// The Input level row's Test: the chosen microphone, heard for its level alone. Nothing is kept.
/// It has a `Microphone` of its own, so a dictation never waits for it.
@MainActor
final class LevelTest: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var level: CGFloat = 0
    /// The microphone being heard, when it isn't the one the test began on.
    @Published private(set) var hearing: String?
    /// Whether a dictation has the microphone, so a test may not start.
    var dictating: () -> Bool = { false }
    /// Behind another app, no "lost the front" would ever end a test, as when one is pressed
    /// through Accessibility.
    var inFront: () -> Bool = { NSApp.isActive }
    private let microphone: Microphone
    private let limit: TimeInterval
    private var run = 0   // so a late level or time limit leaves a newer test alone
    private var timeout: DispatchWorkItem?

    init(microphone: Microphone = Microphone(queueLabel: Config.Queue.levelTest, sampleRate: sampleRate,
                                             tailRule: Config.Recording.tailRule) { log($0) },
         limit: TimeInterval = Config.Recording.levelTest) {
        self.microphone = microphone
        self.limit = limit
    }

    func start(input: String?) {
        guard !running, !dictating(), inFront() else { return }
        running = true
        run += 1
        let this = run, meter = LevelMeterThrottle()
        microphone.open(input: input, listener: MicListener(
            sampleBuffer: { _ in },
            level: { [weak self] rms in
                guard let heard = meter.push(CGFloat(min(1, rms * Config.Recording.levelGain))) else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.show(heard, from: this) } }
            },
            event: { [weak self] event in
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.handle(event, from: this) } }
            }))
        let timeout = DispatchWorkItem { [weak self] in MainActor.assumeIsolated { self?.end(this) } }
        self.timeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + limit, execute: timeout)
    }

    func stop() {
        guard running else { return }
        running = false
        level = 0
        hearing = nil
        timeout?.cancel()
        timeout = nil
        microphone.close()
    }

    /// A dictation starts at once, and the test gets out of its way.
    func yield(to dictation: () -> Void) {
        dictation()
        stop()
    }

    private func show(_ heard: CGFloat, from this: Int) {
        if running, run == this { level = heard }
    }

    private func handle(_ event: MicListener.Event, from this: Int) {
        switch event {
        case .switched(let name): if running, run == this { hearing = name }
        case .failed, .cutShort: end(this)
        default: break
        }
    }

    private func end(_ this: Int) {
        if run == this { stop() }
    }
}

/// Settings while its window is open. Closed, it hears nothing and no microphone is open.
@MainActor
final class SettingsSession: ObservableObject {
    let settings: Settings
    let test: LevelTest
    @Published private(set) var inputs: [AudioInput] = []
    @Published private(set) var defaultInput: AudioDeviceID?
    private(set) var isOpen = false
    private let hardware: AudioHardware
    private let news: DeviceNews
    private let permissionsShown: (Bool) -> Void
    private let allAllowed: () -> Bool
    private var watchers: Set<AnyCancellable> = []

    init(settings: Settings, test: LevelTest, news: DeviceNews, hardware: AudioHardware = .system,
         permissionsShown: @escaping (Bool) -> Void, allAllowed: @escaping () -> Bool) {
        self.settings = settings
        self.test = test
        self.news = news
        self.hardware = hardware
        self.permissionsShown = permissionsShown
        self.allAllowed = allAllowed
    }

    /// `asked` is a page the caller wants. Without one a missing permission comes first, and a
    /// window just opened shows General. Opens no microphone.
    func open(_ asked: SettingsPage?) {
        permissionsShown(true)  // looks again first
        if let asked {
            settings.page = asked
        } else if !allAllowed() {
            settings.page = .permissions
        } else if !isOpen {
            settings.page = .general
        }
        guard !isOpen else { return }
        isOpen = true
        news.set(true)
        NotificationCenter.default.publisher(for: AudioHardware.changed)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.read() } }.store(in: &watchers)
        NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.test.stop() } }.store(in: &watchers)
        settings.$page.filter { $0 != .audio }
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.test.stop() } }.store(in: &watchers)
        // The meter must not go on hearing one microphone while another is ticked.
        settings.$microphone.removeDuplicates().dropFirst()
            .sink { [weak self] _ in MainActor.assumeIsolated { self?.test.stop() } }.store(in: &watchers)
        read()
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        watchers = []
        test.stop()
        news.set(false)
        permissionsShown(false)
    }

    /// Listing microphones only reads CoreAudio properties.
    private func read() {
        inputs = hardware.inputs()
        defaultInput = hardware.defaultInput()
    }
}
