// Oro: press the hotkey, speak, and the words are pasted where the cursor is.

import AVFoundation
import AppKit
import Combine
import OroCore
import OroMac
import OroSpeech
import SwiftUI

/// Adaptive cadence for keeping the hotkey event tap alive without waking idle CPU every 2 seconds.
enum HotkeyWatchdog {
    static func interval(isRunning: Bool) -> TimeInterval {
        isRunning ? Config.Watchdog.hotkeyHealthy : Config.Watchdog.hotkeyRetry
    }

    static func tolerance(isRunning: Bool) -> TimeInterval {
        isRunning ? Config.Watchdog.hotkeyTolerance : 0.2
    }
}

/// Menu-bar image for `symbol`: Oro's wave and cursor, rose while listening, or a template symbol.
/// The rose is drawn into the image: a tint on the status button (`contentTintColor`) drops
/// that icon out of the menu bar. A name macOS does not have falls back to the mark, so the
/// button is never handed nil.
func menuBarImage(symbol: String, listening: Bool, step: Int = Config.Recording.menuWaveMaxStep) -> NSImage {
    guard symbol != Brand.barsSymbol, let image = NSImage(systemSymbolName: symbol, accessibilityDescription: Brand.name)
    else { return Brand.barsImage(listening: listening, step: step) }
    image.isTemplate = true
    return image
}

/// The menu-bar symbol while nothing is being heard.
func menuBarSymbol(for model: DictationMachine.Model) -> String {
    switch model {
    case .ready: return Brand.barsSymbol
    case .loading: return Brand.busySymbol
    case .failed: return Brand.errorSymbol
    case .missing: return Brand.downloadSymbol
    }
}

/// What the menu-bar icon shows: a problem the pill isn't there to show comes before the state.
func menuBarLook(symbol: String, listening: Bool, problem: String?) -> (symbol: String, listening: Bool, label: String) {
    guard let problem else { return (symbol, listening, Brand.name) }
    return (Brand.errorSymbol, false, problem)
}

/// Main-actor, so the compiler keeps its state and its `Task`s on the main thread.
@MainActor
final class Oro: NSObject, NSApplicationDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let settings = Settings()
    let history = History()
    let overlay = Overlay()
    /// The icon Oro last asked for; a problem the pill isn't showing is drawn over it.
    private var icon = (symbol: Brand.busySymbol, listening: false, step: Config.Recording.menuWaveMaxStep)
    private var menuWave = MenuBarWave()
    private var menuWaveTimer: Timer?
    let outputMute = OutputMute()
    let updater = Updater()
    let permissions = Permissions()
    lazy var hotkeys = HotkeyListener(hotkey: settings.hotkey)
    let levelMeter = LevelMeterThrottle(interval: Config.Recording.meterInterval)
    let menuLevelMeter = LevelMeterThrottle(interval: Config.Recording.menuMeterInterval)
    let speech: Speech  // made before any task can use it: a lazy one could be made twice, by two tasks at once
    private let listeningChanges = SerialQueue()  // so quick switches reach `speech` in order
    var ready: Bool { machine.model == .ready }
    private let transcriptions = SerialQueue()
    let paster = Paster()
    private(set) var machine = DictationMachine()
    private var takes: [TakeID: Take] = [:]   // what belongs to each take the machine names
    private var tailTimer: DispatchWorkItem?
    private var clickStages = Stages()  // of the take waiting for a click
    private var flashes = 0            // so a message shown twice isn't freed by the first one's timer
    var pending = PendingPaste()       // a take with no box to go to, waiting for a click
    var clickMonitor: Any?             // installed only while one is waiting
    var pendingExpiry: DispatchWorkItem?
    var hotkeyEscapeMonitor: Any?      // fallback Esc monitor while recording a new hotkey
    private var hotkeyWatchdog: Timer?
    private var hotkeyWatchdogInterval: TimeInterval?
    var modelLoadTask: Task<Void, Never>?
    private let windows = Windows()
    private let panelWindow = PanelWindow()
    private let deviceNews = DeviceNews()
    private lazy var menuPanel = MenuPanel(screen: panelWindow) { [deviceNews] in deviceNews.set($0) }
    private let levelTest = LevelTest()
    private lazy var settingsSession = SettingsSession(
        settings: settings, test: levelTest, news: deviceNews,
        permissionsShown: { [permissions] in permissions.setSettingsVisible($0) },
        allAllowed: { [permissions] in permissions.allAllowed })
    var watchers: Set<AnyCancellable> = []

    override init() {
        speech = Speech(listening: settings.listenForWords)
        super.init()
        overlay.changed = { [weak self] in self?.drawIcon() }
    }

    func applicationWillTerminate(_ notification: Notification) {
        hotkeyWatchdog?.invalidate()
        stopMenuWaveTimer()
        stopWaitingForClick()
        outputMute.restoreSync()
        send(.quit)  // finished takes still waiting their turn go to History
        history.flush()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMainMenu()
        setIcon(Brand.busySymbol)
        setUpPanel()
        levelTest.dictating = { [weak self] in self?.machine.hasPress ?? false }

        if permissions.microphone == .notDetermined { permissions.allowMicrophone() }

        menuPanel.close(before: hotkeys, touched: { [weak self] in self?.hotkeyTouched() },
                        pressed: { [weak self] in self?.hotkeyPressed() })
        hotkeys.onAbandon = { [weak self] in self?.send(.keyAbandoned) }
        hotkeys.onRelease = { [weak self] in self?.hotkeyReleased() }
        hotkeys.onCancel = { [weak self] in self?.hotkeyShortcut() }
        hotkeys.onEscape = { [weak self] in
            // The panel is in front of everything else Escape could end.
            (self?.menuPanel.close() ?? false) || (self?.cancelWriting() ?? false) || (self?.cancelWaitingForClick() ?? false)
        }
        startHotkeys()
        permissions.hotkeyRunning = { [weak self] in self?.hotkeys.isRunning ?? false }
        // Losing Accessibility, or getting it back, must not wait for the slow check of a healthy hotkey.
        permissions.$accessibility.removeDuplicates().filter { $0 != .working }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.startHotkeys() }.store(in: &watchers)
        permissions.refresh()
        // Settings lists any permission still needed, with a button for each.
        if !permissions.allAllowed { openSettings(page: .permissions) }
        settings.$model.dropFirst().sink { [weak self] model in
            guard let self else { return }
            self.loadModel(model)
            if self.settings.listenForWords, model.supportsWordSpotter { self.downloadSpotter() }
        }.store(in: &watchers)
        settings.$showPill.sink { [weak self] in self?.overlay.enabled = $0 }.store(in: &watchers)
        settings.$pasteOnLateClick.dropFirst().sink { [weak self] in if !$0 { _ = self?.cancelWaitingForClick() } }.store(in: &watchers)
        // Sent before the setting changes, so a press this ends is released under its own mode.
        settings.$mode.sink { [weak self] mode in
            guard let self else { return }
            self.hotkeys.setToggle(mode == .toggle)
            if !self.hotkeys.isWatching { self.startHotkeys() }
        }.store(in: &watchers)
        settings.$holdDelay.sink { [weak self] in self?.hotkeys.delay = $0 }.store(in: &watchers)
        settings.$listenForWords.sink { [weak self] on in
            guard let self else { return }
            self.listeningChanges.add { [speech = self.speech] in await speech.listen(on) }
            if on, self.settings.model.supportsWordSpotter { self.downloadSpotter() }
        }.store(in: &watchers)
        NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
            .sink { [weak self] _ in
                self?.settings.refreshStartAtLogin()
                self?.permissions.refresh()
                self?.startHotkeys()
            }.store(in: &watchers)
        NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)
            .sink { [weak self] _ in self?.warmUpAfterWake() }.store(in: &watchers)
        loadModel(settings.model)
        updater.startDailyChecks { [weak self] in self?.offerUpdateWhenIdle($0) }
        whatsNewAfterUpdate()
    }

    /// Minimal menu bar so standard shortcuts (⌘W, ⌘,, ⌘Q, ⌘X/C/V/A/Z) work in Settings and History.
    func installMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu(title: Brand.name)
        let settingsItem = appMenu.addItem(withTitle: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.target = self
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Quit \(Brand.name)", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let fileMenu = NSMenu(title: "File")
        fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = fileMenu
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = editMenu
        main.addItem(editItem)

        NSApp.mainMenu = main
    }

    // Opening Oro again shows Settings, which matters when a full menu bar hides the icon.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        showSettings()
        return false
    }

    // Starts the hotkey, and checks periodically in case it is granted late, revoked or stale.
    // Polls every 2s while stopped, and backs off to a 30s coalesced timer while running.
    func startHotkeys() {
        let wasRunning = hotkeys.isRunning
        _ = hotkeys.start()  // also repairs the listening tap
        let running = hotkeys.isRunning
        if running != wasRunning { permissions.refresh() }
        let healthy = running && hotkeys.isWatching  // either tap missing is retried soon
        let interval = HotkeyWatchdog.interval(isRunning: healthy)
        if hotkeyWatchdog == nil || hotkeyWatchdogInterval != interval {
            hotkeyWatchdog?.invalidate()
            hotkeyWatchdogInterval = interval
            let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.startHotkeys() }  // on the main run loop, below
            }
            timer.tolerance = HotkeyWatchdog.tolerance(isRunning: healthy)
            RunLoop.main.add(timer, forMode: .common)
            hotkeyWatchdog = timer
        }
    }

    // MARK: Model

    func loadModel(_ model: SpeechModel) {
        modelLoadTask?.cancel()
        modelLoadTask = nil
        if settings.downloading[model] != nil {  // it loads once it's all here
            modelIs(.loading)
            settings.status = "Downloading \(model.title)…"
            settings.state = .downloading
            return
        }
        guard model.isDownloaded else {
            modelIs(.missing)
            settings.status = "Download \(model.title) to start."
            settings.state = .attention
            // A download can end while you dictate into another model, and the window would take focus.
            whenIdle { [weak self] in
                guard let self, settings.model == model, !model.isDownloaded else { return }
                openSettings(page: .model)
            }
            return
        }
        modelIs(.loading)
        settings.status = "Loading \(model.title)…"
        settings.state = .writing
        modelLoadTask = Task {
            do {
                try await speech.load(model)
                guard !Task.isCancelled, settings.model == model else { return }
                let waiting = machine.hasWaiting
                settings.status = "Ready: \(model.title)"
                settings.state = .done
                modelIs(.ready)
                // So the next dictation is as fast as the rest; a waiting take's own transcription does that.
                if !waiting { try await speech.warmUp() }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, settings.model == model, !ready else { return }
                if model.isTinyAsr, let cacheDir = TinyASR.defaultCacheDirectory() {
                    let repaired = await Task.detached(priority: .userInitiated) { () -> Bool in
                        guard let resolved = try? TinyASR.resolve(),
                              resolved.directory.standardizedFileURL == cacheDir.standardizedFileURL else {
                            return false
                        }
                        return TinyASR.repairCorruptFiles(in: cacheDir)
                    }.value
                    guard !Task.isCancelled, settings.model == model, !ready else { return }
                    if repaired {
                        log("tinyasr cache corrupt; cleared for repair: \(error.localizedDescription)")
                        settings.status = "TinyASR files look corrupted. Download them again to repair."
                        settings.state = .attention
                        modelIs(.missing)
                        whenIdle { [weak self] in
                            guard let self, settings.model == model, !model.isDownloaded else { return }
                            openSettings(page: .model)
                        }
                        return
                    }
                }
                log("could not load \(model.title): \(error.localizedDescription)")
                settings.status = "Could not load \(model.title): \(error.localizedDescription)"
                settings.state = .failed
                modelIs(.failed)
            }
        }
    }

    /// The icon goes by the machine's model, so it is set once the machine knows.
    private func modelIs(_ model: DictationMachine.Model) {
        send(.model(model))
        setModelIcon()
    }

    /// The icon for the model's state. The listening one outranks it: a press can retry a load.
    private func setModelIcon() {
        if !machine.isListening { setIcon(menuBarSymbol(for: machine.model)) }
    }

    /// The model goes cold during sleep, which makes the first dictation after waking slow.
    /// One silent pass, as at launch, warms it again; a dictation under way has done that already.
    func warmUpAfterWake() {
        hotkeys.restart()  // a tap that says it is on may still have gone deaf in sleep
        permissions.refresh()
        startHotkeys()
        DispatchQueue.main.asyncAfter(deadline: .now() + Config.Warmup.wakeDelay) { [weak self] in
            guard let self, ready, !machine.isBusy else { return }
            Task { try? await self.speech.warmUp() }
        }
    }

    /// Download progress may use the pill when nothing else is on it, or only takes waiting for a model.
    var pillFree: Bool {
        overlay.content.yieldsToProgress(listening: machine.isListening, recordingHotkey: settings.recordingHotkey,
                                     ready: ready, busy: machine.isBusy)
    }

    /// A download is over, however it ended: its progress has nothing else to take it down.
    private func downloadEnded(_ model: SpeechModel) {
        settings.downloading[model] = nil
        if overlay.content == .downloading { send(.pillFreed) }
    }

    func download(_ model: SpeechModel) {
        settings.downloading[model] = 0
        settings.status = "Downloading \(model.title)…"
        settings.state = .downloading
        if settings.model == model, !ready { modelIs(.loading) }
        Task {
            do {
                try await model.download { [weak self] fraction in
                    DispatchQueue.main.async {
                        guard let self else { return }
                        self.settings.downloading[model] = fraction
                        if self.pillFree {
                            self.overlay.show(.message(.downloading, "Downloading model… \(Int(fraction * 100))%"))
                        }
                    }
                }
                downloadEnded(model)
                if settings.model == model {
                    loadModel(model)
                } else if settings.downloading.isEmpty {
                    // Back to the selected model's own status.
                    if ready {
                        settings.status = "Ready: \(settings.model.title)"
                        settings.state = .done
                    } else {
                        loadModel(settings.model)
                    }
                }
            } catch {
                downloadEnded(model)
                settings.status = "Download failed: \(error.localizedDescription)"
                settings.state = .failed
                send(.downloadFailed)  // told once the pill is free
                if settings.model == model, !ready { modelIs(model.isDownloaded ? .failed : .missing) }
            }
        }
    }

    /// Fetches the word-spotting model the first time listening for words is turned on.
    func downloadSpotter() {
        guard !WordSpotter.isDownloaded, !settings.spotterDownloading else { return }
        settings.spotterDownloading = true
        Task {
            do {
                try await WordSpotter.download()
                settings.spotterDownloading = false
            } catch {
                settings.spotterDownloading = false
                settings.listenForWords = false
                send(.downloadFailed)
            }
        }
    }

    // MARK: Hotkey

    /// The hotkey went down, before it counts: start hearing now, so nothing said right away is lost.
    /// The audio is kept if the press goes on to count, and dropped otherwise.
    func hotkeyTouched() {
        send(.keyDown(micAllowed: permissions.micAllowed))
    }

    func hotkeyPressed() {
        send(.pressed(toggle: settings.mode == .toggle, micAllowed: permissions.micAllowed))
    }

    func hotkeyReleased() {
        send(.released(hold: settings.mode == .hold))
    }

    /// The held modifier turned into a shortcut.
    func hotkeyShortcut() {
        send(.shortcut(hold: settings.mode == .hold))
    }

    func changeHotkey() {
        if settings.recordingHotkey {
            cancelHotkeyRecording()
            return
        }
        guard hotkeys.isRunning else {
            send(.messageShown)
            flash("Allow Accessibility in Settings", .attention)
            return
        }
        settings.recordingHotkey = true
        overlay.show(.hotkeyPrompt)
        if let old = hotkeyEscapeMonitor { NSEvent.removeMonitor(old) }
        hotkeyEscapeMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == escapeKey else { return event }
            self?.cancelHotkeyRecording()
            return nil
        }
        hotkeys.record { [weak self] key in
            guard let self else { return }
            self.removeHotkeyEscapeMonitor()
            self.settings.recordingHotkey = false
            self.hotkeyRecordingEnded()
            if let key {
                self.settings.hotkey = key
                if !self.hotkeys.isWatching { self.startHotkeys() }
            }
        }
    }

    func cancelHotkeyRecording() {
        removeHotkeyEscapeMonitor()
        guard settings.recordingHotkey else { return }
        settings.recordingHotkey = false
        hotkeys.cancelRecording()
        hotkeyRecordingEnded()
    }

    private func hotkeyRecordingEnded() {
        switch overlay.content.afterRecording(listening: machine.isListening) {
        case .leave: break
        case .showListening: overlay.show(.listening)
        case .free: send(.pillFreed)
        }
    }

    private func removeHotkeyEscapeMonitor() {
        if let monitor = hotkeyEscapeMonitor { NSEvent.removeMonitor(monitor) }
        hotkeyEscapeMonitor = nil
    }

    // MARK: Dictation

    /// `stages` are those of the paste that just ended, kept if its text goes on waiting for a click.
    private func send(_ event: DictationMachine.Event, stages: Stages = Stages()) {
        let asking = pending.isWaiting || settings.recordingHotkey
        let effects = machine.handle(event, pillAsking: asking)
        let playStopAfterRestore = effects.contains(.restoreSound)
            && effects.contains { $0 == .showWriting || $0 == .showLoading || $0 == .showKeeping }
        for effect in effects {
            perform(effect, stages: stages, playStopAfterRestore: playStopAfterRestore)
        }
    }

    private func perform(_ effect: DictationMachine.Effect, stages: Stages, playStopAfterRestore: Bool) {
        switch effect {
        case .create(let id):
            let take = Take(id: id)
            take.targetPid = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if let pid = take.targetPid { Focus.warmWebContent(for: pid) }
            takes[id] = take
        case .drop(let id):
            if let take = takes.removeValue(forKey: id) {
                take.detachStream()?.cancel()
                _ = take.drainSamples()
            }
        case .openMicrophone(let id):
            if let take = takes[id] { openMicrophone(for: take) }
        case .closeMicrophone:
            microphone.close()
        case .openModelSettings:
            openSettings(page: .model)
        case .openPermissionsSettings:
            openSettings(page: .permissions)  // a missing permission
        case .stopWaitingForClick:
            _ = cancelWaitingForClick(forNewTake: true)
        case .readTarget(let id):
            if let take = takes[id] { readTarget(for: take) }
        case .retryTarget(let id):
            // Chrome and Electron apps show their text boxes a moment after being asked.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.send(.targetRetryDue(id)) }
        case .awaitTarget(let id):
            DispatchQueue.main.asyncAfter(deadline: .now() + Config.Recording.targetWait) { [weak self] in
                self?.send(.targetWaitElapsed(id))
            }
        case .showListening:
            menuWave.returnToRest(reduceMotion: NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
            menuLevelMeter.reset()
            setIcon(Brand.barsSymbol, listening: true)
            startMenuWave()
            overlay.model.keyName = settings.hotkey.capName
            overlay.show(.listening)
        case .showSwitched(let name):
            if !settings.recordingHotkey { show(.switched(name), for: Design.Motion.flash) }
        case .startCues(let id):
            Brand.playStartSound()
            DispatchQueue.main.asyncAfter(deadline: .now() + Design.Motion.tone) { [weak self] in
                if self?.machine.listening == id { self?.outputMute.mute() }
            }
            // Rebuild the word spotter now if words.txt changed, so it's ready when you stop.
            // Detached, so it doesn't wait for the main thread to be free.
            Task.detached(priority: .userInitiated) { [speech, model = settings.model] in await speech.readWords(for: model) }
            if machine.model == .ready, let take = takes[id] {
                startStream(for: take)
            }
        case .markReleased(let id):
            takes[id]?.released = Date()
            takes[id]?.releasedAt = ReleaseTail.releaseTime(
                event: hotkeys.eventTime, now: ProcessInfo.processInfo.systemUptime)
        case .restoreSound:
            if playStopAfterRestore {
                outputMute.restore { Brand.playStopSound() }
            } else {
                outputMute.restore()
            }
        case .showWriting, .showLoading, .showKeeping:
            if !playStopAfterRestore { Brand.playStopSound() }
            setModelIcon()
            rest(effect == .showKeeping ? .keeping : effect == .showLoading ? .loading : .writing)
        case .showPill(let pill):
            rest(pill)
        case .retryLoad:
            loadModel(settings.model)
        case .startTail(let id):
            // The tap keeps running until the microphone has heard you finish, or the timer ends it,
            // so a word still sounding at release isn't cut.
            let timer = DispatchWorkItem { [weak self] in
                MainActor.assumeIsolated { self?.send(.tailElapsed(id)) }  // on the main queue, below
            }
            takes[id]?.stages.begin(.releaseTail)
            tailTimer = timer
            let now = ProcessInfo.processInfo.systemUptime, release = takes[id]?.releasedAt ?? now
            DispatchQueue.main.asyncAfter(deadline: .now() + ReleaseTail.timerDelay(
                release: release, now: now, longest: Config.Recording.releaseTail,
                floor: Config.Recording.releaseTailFloor), execute: timer)
            // Ignored by the machine if the tail has ended some other way by then.
            microphone.endTail(after: release) { [weak self] in self?.send(.tailElapsed(id)) }
        case .finishTail(let id):
            tailTimer?.cancel()
            tailTimer = nil
            takes[id]?.stages.end(.releaseTail)
            microphone.close { [self] in send(.microphoneClosed(id)) }
        case .showIdle:
            setModelIcon()
        case .transcribe(let id):
            if let take = takes[id] { transcribe(take) }
        case .paste(let id, let text):
            guard let take = takes[id] else { return }
            log(String(format: "written %.2fs after release", Date().timeIntervalSince(take.released ?? .now)))
            let stages = take.stages  // not `take`, whose audio must not live as long as the paste
            let pinnedPid = take.targetPid ?? take.target?.app
            paster.deliver(text, to: take.target, targetPid: pinnedPid, stages: stages) { [weak self] outcome in
                self?.send(.pasteEnded(outcome, text: text), stages: stages)
            }
        case .remember(let text):
            history.add(text)
        case .keepForClick(let text, let outcome):
            guard case .kept(let message) = outcome else { return }
            if pending.begin(text, after: outcome, enabled: settings.pasteOnLateClick) {
                clickStages = stages
                waitForClick()
            } else {
                flash(message, .attention)
            }
        case .flash(let notice):
            switch notice {
            case .microphoneNotAllowed: flash("Allow Microphone in Settings", .attention)
            case .microphoneUnavailable: flash("Microphone unavailable", .failed)
            case .nothingHeard: flash("Didn't hear anything", .attention)
            case .writeFailed: flash("Couldn't write that. Try again.", .failed)
            case .earlierWriteFailed(let several):
                flash(several ? "Earlier dictations couldn't be written" : "An earlier dictation couldn't be written", .failed)
            case .cancelled: flash("Cancelled", .attention)
            case .downloadFailed: flash("Download failed", .failed)
            case .keptWithoutModel(let missing):
                flash(missing ? "No speech model · dictation kept" : "Model didn't load · dictation kept", .failed)
            case .pasted: flash("Pasted", .done, for: Design.Motion.pasted)
            case .sent(let message): flash(message, .done, for: Design.Motion.pasted)
            case .kept(let message): flash(message, .attention)
            }
        }
    }

    /// The box you were in when you started is where the text goes, read off the main thread.
    private func readTarget(for take: Take) {
        let id = take.id, stages = take.stages, pinnedPid = take.targetPid
        stages.begin(.targetRead)
        Focus.read(now: true, Focus.current) { [weak self] found in
            stages.end(.targetRead)
            guard let self, let take = takes[id] else { return }
            // Reject any read from a different PID than the one pinned at keyDown.
            let accepted = Focus.acceptTarget(found, pinnedPid: pinnedPid)
            // A second read that finds nothing keeps what the first one saw.
            if take.target?.editable != true { take.target = accepted ?? take.target }
            send(.targetRead(id, editable: accepted?.editable == true))
        }
    }

    let microphone = Microphone(queueLabel: Config.Queue.microphone, sampleRate: sampleRate,
                                tailRule: Config.Recording.tailRule) { log($0) }

    /// Starts the microphone, adding its audio to `take`, without waiting for it.
    /// If it won't start, `microphoneFailed` is called on the main thread.
    func openMicrophone(for take: Take) {
        levelTest.yield { startMicrophone(for: take) }
    }

    private func startMicrophone(for take: Take) {
        take.stages.begin(.keyToAudio)
        levelMeter.reset()
        menuLevelMeter.reset()
        let meter = levelMeter, menuMeter = menuLevelMeter, id = take.id
        // The listener's closures run off the main thread; the take is only used back on it.
        nonisolated(unsafe) let failing = take
        microphone.open(input: settings.microphone, listener: MicListener(
            sampleBuffer: { chunk in
                take.appendSamples(chunk)
                take.stages.end(.keyToAudio)
            },
            level: { rms in
                let normalized = CGFloat(min(1, rms * Config.Recording.levelGain))
                if let emitted = meter.push(normalized) {
                    DispatchQueue.main.async {
                        if self.machine.listening == id { self.overlay.model.push(emitted) }
                    }
                }
                if let menuEmitted = menuMeter.push(normalized) {
                    DispatchQueue.main.async {
                        if self.machine.listening == id { self.menuWave.setLevel(menuEmitted) }
                    }
                }
            },
            event: { event in
                switch event {
                case .opening:
                    if take.noteMicrophoneOpening() {
                        take.detachStream()?.cancel()
                    }
                    take.stages.begin(.microphoneStart)
                case .switched(let name):
                    DispatchQueue.main.async { self.send(.microphoneSwitched(id, name)) }
                case .started: take.stages.end(.microphoneStart)
                case .closing: take.stages.begin(.microphoneClose)
                case .closed:
                    take.stages.end(.keyToAudio)
                    take.stages.end(.microphoneStart)
                    take.stages.end(.microphoneClose)
                case .failed:
                    DispatchQueue.main.async { self.microphoneFailed(failing) }
                case .cutShort:
                    DispatchQueue.main.async { self.microphoneCutShort(failing) }
                }
            }))
    }

    /// The microphone wouldn't start for `take`.
    func microphoneFailed(_ take: Take) {
        take.stages.end(.keyToAudio)
        take.stages.end(.microphoneStart)
        send(.microphoneFailed(take.id))
    }

    /// The microphone was lost part way through `take`. Failing the take would drop what
    /// was said, so it ends as if released, and that gets written.
    func microphoneCutShort(_ take: Take) {
        guard machine.listening == take.id else { return microphoneFailed(take) }
        take.stages.end(.keyToAudio)
        send(.released(hold: true))
    }

    /// Puts up what the pill rests on: a request still open, or else what the takes call for.
    private func rest(_ pill: DictationMachine.Pill) {
        switch PillContent.freed(pill, clickWaiting: pending.isWaiting, recordingHotkey: settings.recordingHotkey) {
        case .clickRequest: overlay.show(.clickRequest)
        case .hotkeyPrompt: overlay.show(.hotkeyPrompt)
        case .resting(let pill): overlay.show(.resting(pill))
        default: overlay.hide()
        }
    }

    /// Starts live streaming for `take` when the active backend supports it.
    private func startStream(for take: Take) {
        let languages = settings.languages
        nonisolated(unsafe) let targetTake = take
        Task.detached(priority: .userInitiated) { [speech] in
            guard let session = try? await speech.startStream(languages: languages) else { return }
            if !targetTake.attachStream(session) {
                session.cancel()
            }
        }
    }

    /// Writes what a released take said, after the takes spoken before it.
    private func transcribe(_ take: Take) {
        let stream = take.detachStream()
        let rawSamples = take.drainSamples()
        let languages = settings.languages
        // A `@Sendable` job, so it runs off the main thread.
        transcriptions.add { [self] in
            let transcript = await Take.transcribe(
                rawSamples: rawSamples,
                stream: stream,
                stages: take.stages,
                trim: trimSilence,
                batchWrite: { audio, mark in
                    try await speech.write(audio, languages: languages, mark: mark)
                },
                onError: { log($0) }
            )
            await send(.transcribed(take.id, transcript))
        }
    }

    /// Escape while "Writing…" drops the newest take's text. Returns whether it did, so
    /// the key is only swallowed when it had a job and otherwise reaches the focused app.
    func cancelWriting() -> Bool {
        guard machine.canCancel else { return false }
        send(.escape)
        return true
    }

    // MARK: Late click

    /// Shows the waiting pill and listens for the next click anywhere, until a paste, the window's end, or a cancel.
    func waitForClick() {
        overlay.model.clickEnds = Date().addingTimeInterval(Config.LateClick.window)
        overlay.show(.clickRequest)
        if let old = clickMonitor { NSEvent.removeMonitor(old) }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + Config.LateClick.settle) { self?.clickSettled() }
        }
        pendingExpiry?.cancel()
        let expiry = DispatchWorkItem { [weak self] in
            guard let self, pending.expire() else { return }
            stopWaitingForClick()
        }
        pendingExpiry = expiry
        DispatchQueue.main.asyncAfter(deadline: .now() + Config.LateClick.window, execute: expiry)
    }

    /// A moment after a click, once focus has moved: paste into the box if it takes text.
    func clickSettled() {
        guard pending.isWaiting else { return }
        Focus.read(Focus.current) { [weak self] found in
            guard let self, let found else { return }
            let ours = found.app == ProcessInfo.processInfo.processIdentifier
            guard let text = pending.clicked(editable: found.editable, secure: found.secure != .no, ours: ours) else { return }
            stopWaitingForClick(pasting: true)
            paster.deliver(text, to: found, targetPid: found.app, stages: clickStages) { [weak self] outcome in
                self?.send(.pasteEnded(outcome, text: nil))
            }
        }
    }

    /// Escape, a new take, or the setting turned off. True when something was waiting.
    func cancelWaitingForClick(forNewTake: Bool = false) -> Bool {
        guard pending.stop() else { return false }
        stopWaitingForClick(forNewTake: forNewTake)
        return true
    }

    /// Removes the monitor and timer, and clears the waiting pill if it is still the one showing.
    /// A new take clears it too, though by then it counts as listening. A late click's paste
    /// leaves it to the takes still being written, so Escape has a pill to go with.
    func stopWaitingForClick(forNewTake: Bool = false, pasting: Bool = false) {
        pending.stop()
        if let monitor = clickMonitor { NSEvent.removeMonitor(monitor) }
        clickMonitor = nil
        pendingExpiry?.cancel()
        pendingExpiry = nil
        let shown = overlay.saying == .clickRequest && (forNewTake || !machine.isListening)
        if pasting {
            send(.lateClickPasting(requestShown: shown))
        } else if shown {
            if forNewTake { overlay.hide() } else { send(.pillFreed) }
        }
    }

    func flash(_ message: String, _ status: Status, for seconds: TimeInterval = Design.Motion.flash) {
        show(.message(status, message), for: seconds)
    }

    /// Puts `phase` on the pill for `seconds`, then gives the pill back.
    private func show(_ phase: OverlayModel.Phase, for seconds: TimeInterval) {
        flashes += 1
        let this = flashes
        overlay.show(phase)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            // Leaves the pill alone if something newer replaced this message.
            guard let self, this == flashes, overlay.saying == phase else { return }
            switch PillContent.afterMessage(listening: machine.isListening) {
            case .showListening: overlay.show(.listening)
            default: send(.pillFreed)
            }
        }
    }

    // MARK: Menu-bar panel

    private func setUpPanel() {
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePanel)
        statusItem.button?.sendAction(on: [.leftMouseDown, .rightMouseDown])
        panelWindow.anchor = { [weak self] in
            self?.statusItem.button.flatMap { button in button.window?.convertToScreen(button.convert(button.bounds, to: nil)) }
        }
        panelWindow.clickedAway = { [weak self] in self?.menuPanel.close() }
    }

    @objc private func togglePanel() {
        if menuPanel.close() { return }
        permissions.refresh()
        let changes = [settings.objectWillChange.eraseToAnyPublisher(), history.objectWillChange.eraseToAnyPublisher(),
                       permissions.objectWillChange.eraseToAnyPublisher(), updater.objectWillChange.eraseToAnyPublisher()]
        menuPanel.open(changes: Publishers.MergeMany(changes).eraseToAnyPublisher(),
                       read: { [unowned self] in panelState() },
                       act: { [weak self] in self?.panelAsked($0) })
    }

    private func panelState() -> PanelState {
        PanelState(
            header: PanelState.header(micAllowed: permissions.micAllowed, accessibility: permissions.accessibility,
                                      ready: ready, status: settings.status, mode: settings.mode, key: settings.hotkey.name),
            entries: Array(history.entries.prefix(5)), inputs: microphone.inputs(), chosen: settings.microphone,
            defaultInput: AudioHardware.system.defaultInput(), model: settings.model,
            models: SpeechModel.allCases.filter(\.isDownloaded), version: updater.current,
            update: updater.available, updating: updater.busy ? updater.status : nil)
    }

    private func panelAsked(_ action: PanelAction) {
        let entries = history.entries
        switch action {
        case .microphone(let id): settings.microphone = id
        case .model(let model):
            // The one in use isn't loaded again, unless it isn't there.
            if model != settings.model || ![.ready, .loading].contains(machine.model) { settings.model = model }
        case .more: panelWindow.popUp(panelState().more) { [weak self] in self?.panelAsked($0) }
        case .microphones, .models: break  // the panel opens these itself
        case .fix, .copyLast, .pasteAgain, .copy, .showAll, .moreModels, .settings,
             .editWords, .whatsNew, .checkForUpdates, .installUpdate, .quit, .close:
            menuPanel.close()
            switch action {
            case .fix: openSettings(page: .permissions)
            case .copyLast: entries.first.map { copyToClipboard($0.text) }
            case .copy(let id): entries.first { $0.id == id }.map { copyToClipboard($0.text) }
            case .pasteAgain: entries.first.map { pasteAgain($0.text) }
            case .showAll: showHistory()
            case .moreModels: openSettings(page: .model)
            case .settings: showSettings()
            case .editWords: editWords()
            case .whatsNew: showCurrentNotes()
            case .checkForUpdates: checkForUpdates()
            case .installUpdate: installUpdate()
            case .quit: NSApp.terminate(nil)
            default: break
            }
        }
    }

    /// Pastes `text` into the app in front, or into `app` only. It is in History already, so it isn't added again.
    private func pasteAgain(_ text: String, to app: pid_t? = nil, _ steps: PasteAgain.Steps = PasteAgain.Steps()) {
        _ = cancelWaitingForClick()  // or the next click would paste as well
        PasteAgain.run(steps, to: app) { [weak self] target in
            guard let self else { return }
            send(.lateClickPasting(requestShown: false))
            paster.deliver(text, to: target, targetPid: target?.app) { [weak self] outcome in
                self?.send(.pasteEnded(outcome, text: nil))
            }
        }
    }

    // MARK: Windows

    func showHistory() {
        let window = windows.history(history) { [weak self] text, app in
            guard let app = app as? NSRunningApplication else {
                // There is no app to go back to, so there is no box: the text stays on the clipboard.
                self?.pasteAgain(text, PasteAgain.Steps(read: { $0(nil) }))
                return
            }
            NSApp.yieldActivation(to: app)
            app.activate()
            self?.pasteAgain(text, to: app.processIdentifier)
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    @objc func showSettings() {
        openSettings(page: nil)
    }

    func openSettings(page: SettingsPage?) {
        settings.refreshStartAtLogin()
        settingsSession.open(page)
        let window = windows.window("\(Brand.name) Settings", closed: { [weak self] in
            self?.cancelHotkeyRecording()
            self?.settingsSession.close()
        }, dress: SettingsView.dress) {
            SettingsView(updater: updater, permissions: permissions, session: settingsSession, actions: SettingsActions(
                changeHotkey: { [weak self] in self?.changeHotkey() },
                download: { [weak self] in self?.download($0) },
                installUpdate: { [weak self] in self?.installUpdate() },
                editWords: { [weak self] in self?.editWords() },
                whatsNew: { [weak self] in self?.showCurrentNotes() }))
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func editWords() {
        let folder = Config.Paths.words.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if !FileManager.default.fileExists(atPath: Config.Paths.words.path) {
                try Words.template.write(to: Config.Paths.words, atomically: true, encoding: .utf8)
            }
        } catch {
            log("could not prepare words.txt: \(error.localizedDescription)")
            send(.messageShown)
            flash("Couldn't open word list", .failed)
            if !machine.isWorking {
                let alert = NSAlert()
                alert.messageText = "Couldn't create word list"
                alert.informativeText = error.localizedDescription
                NSApp.activate()
                alert.runModal()
            }
            return
        }
        if !NSWorkspace.shared.open(Config.Paths.words) {
            log("could not open \(Config.Paths.words.lastPathComponent)")
            send(.messageShown)
            flash("Couldn't open word list", .failed)
        }
    }

    /// Sets the menu-bar icon. It is drawn in the menu bar's own colour, except
    /// while listening, when it turns rose. The rose is in the image; tinting the
    /// button itself clears the icon on the menu bar.
    func setIcon(_ symbol: String, listening: Bool = false) {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !listening {
            if symbol == Brand.barsSymbol, !reduceMotion, menuWave.step < menuWave.maxStep {
                menuWave.returnToRest(reduceMotion: false)
                icon = (symbol, false, menuWave.step)
                drawIcon()
                if menuWaveTimer == nil { startMenuWave() }
                return
            }
            stopMenuWaveTimer()
            menuWave.reset()
        }
        icon = (symbol, listening, listening ? menuWave.step : Config.Recording.menuWaveMaxStep)
        drawIcon()
    }

    private func startMenuWave() {
        stopMenuWaveTimer()
        let timer = Timer(timeInterval: Config.Recording.menuMeterInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.stepMenuWave() }
        }
        RunLoop.main.add(timer, forMode: .common)
        menuWaveTimer = timer
    }

    private func stopMenuWaveTimer() {
        menuWaveTimer?.invalidate()
        menuWaveTimer = nil
    }

    private func stepMenuWave() {
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if !machine.isListening {
            guard icon.symbol == Brand.barsSymbol else {
                stopMenuWaveTimer()
                menuWave.reset()
                return
            }
            let next = menuWave.tick(reduceMotion: reduceMotion)
            if next != icon.step {
                icon.step = next
                drawIcon()
            }
            if next >= menuWave.maxStep {
                stopMenuWaveTimer()
            }
            return
        }
        let next = menuWave.tick(reduceMotion: reduceMotion)
        guard next != icon.step else { return }
        icon.step = next
        drawIcon()
    }

    private func drawIcon() {
        guard let button = statusItem.button else { return }
        let look = menuBarLook(symbol: icon.symbol, listening: icon.listening, problem: overlay.problem)
        let step = look.symbol == Brand.barsSymbol ? icon.step : Config.Recording.menuWaveMaxStep
        button.contentTintColor = nil
        button.image = menuBarImage(symbol: look.symbol, listening: look.listening, step: step)
        button.toolTip = overlay.problem
        button.setAccessibilityLabel(look.label)
    }
}

// `Oro --make-icon out.png` draws the app icon from Brand; build.sh uses it.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--make-icon" {
    try Brand.writeIcon(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
}

// `Oro --render-settings folder` saves each Settings page as a PNG, to look at the layout without a screen.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--render-settings" {
    let app = NSApplication.shared
    app.setActivationPolicy(.accessory)
    try PillPictures.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    try PanelPictures.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    try await SettingsPictures.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    try await HistoryPictures.write(to: URL(fileURLWithPath: CommandLine.arguments[2]))
    exit(0)
}

// `Oro --transcribe file.wav` prints the text, to check the model without a microphone.
if let file = HeadlessOro.path(after: "--transcribe", in: CommandLine.arguments) {
    let oro = HeadlessOro()
    try await oro.loadModel()
    let audio = trimSilence(try Speech.samples(inFile: file))
    guard !audio.isEmpty else { print("(silence)"); exit(0) }
    try await oro.downloadSpotterIfWanted()
    print(try await oro.speech.write(audio, languages: oro.settings.languages))
    exit(0)
}

// `Oro --bench folder` times that path over a folder of recordings and prints JSON; see README.md.
if let folder = HeadlessOro.path(after: "--bench", in: CommandLine.arguments) {
    do {
        print(try await Bench.run(folder: URL(fileURLWithPath: folder)))
        exit(0)
    } catch {
        note("bench failed: \(error.localizedDescription)")
        exit(1)
    }
}

// `Oro --bench-stream folder` times live streaming post-release `finish()` latency and WER.
if let folder = HeadlessOro.path(after: "--bench-stream", in: CommandLine.arguments) {
    do {
        print(try await Bench.run(folder: URL(fileURLWithPath: folder), streaming: true))
        exit(0)
    } catch {
        note("bench failed: \(error.localizedDescription)")
        exit(1)
    }
}

let app = NSApplication.shared
let delegate = Oro()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
