import AVFoundation
import Combine
import CoreAudio
import OroCore
import XCTest
@testable import Oro
@testable import OroMac
import class Oro.Settings  // SwiftUI has a `Settings` too

/// Stands in for an audio engine: no microphone, no hardware.
private final class Engine: CaptureEngine, @unchecked Sendable {
    var tap: (@Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void)?
    var isRunning = false
    let startFails: Bool
    init(startFails: Bool) { self.startFails = startFails }
    var hardwareSampleRate: Double { 16_000 }
    var tapFormat: AVAudioFormat { AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)! }
    var inputLatency: TimeInterval? { 0 }
    var input: (id: String, name: String)? { ("built-in", "Built-in Microphone") }
    func observeChanges(_ handler: @escaping @Sendable () -> Void) {}
    func start(tap: @escaping @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void) throws {
        if startFails { throw NSError(domain: "fake", code: 1) }
        self.tap = tap
        isRunning = true
    }
    func stop() { isRunning = false }
}

/// A real `Microphone` over fake engines, counting each one asked for.
private final class Mic: @unchecked Sendable {
    private(set) var engines: [Engine] = []
    var startFails = false
    /// A connected microphone, device 2, whose engine never starts.
    private let broken = AudioInput(id: "pods", device: 2, name: "AirPods Pro", kind: .bluetooth)
    private(set) var microphone: Microphone!

    init() {
        microphone = Microphone(queueLabel: "test", sampleRate: 16_000,
                                tailRule: ReleaseTail.Rule(quiet: 0.01, belowPeak: 35, ceiling: -45), log: { _ in },
                                timing: .init(retries: 1, retryDelay: 0.001, check: 60),
                                hardware: AudioHardware(inputs: { [broken] in [broken] }, defaultInput: { 1 })) { [unowned self] device in
            let engine = Engine(startFails: startFails || device == broken.device)
            engines.append(engine)
            return engine
        }
    }

    var opened: Int { microphone.queue.sync { engines.count } }
    var running: Int { microphone.queue.sync { engines.filter(\.isRunning).count } }

    func speak(_ level: Float) {
        let tap = microphone.queue.sync { engines.last?.tap }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 512)!
        buffer.frameLength = 512
        for i in 0..<512 { buffer.floatChannelData![0][i] = level }
        tap?(buffer, AVAudioTime(hostTime: mach_absolute_time()))
    }
}

private final class Taken: @unchecked Sendable {
    private let lock = NSLock()
    private var audio: [Float] = []
    var count: Int { lock.withLock { audio.count } }
    func add(_ chunk: [Float]) { lock.withLock { audio += chunk } }
}

private final class Flag {
    var on = false
}

/// The hotkey's and the dictation's own rules, joined as `main.swift` joins them, over a fake microphone.
@MainActor
private final class Press {
    let dictation = Mic()
    private var hotkey = HotkeyMachine(hotkey: .rightOption, modifierCodes: [Hotkey.rightOption.keyCode], delay: 0.3)
    private var machine = DictationMachine(model: .ready)
    private let test: LevelTest

    init(test: LevelTest) {
        self.test = test
        test.dictating = { [unowned self] in machine.hasPress }
    }

    func key(down: Bool) {
        handle(.key(.init(kind: .modifiers, code: Hotkey.rightOption.keyCode, modifierDown: down)))
    }

    func otherKey() { handle(.key(.init(kind: .down, code: 0))) }
    func delayElapses() { handle(.delayElapsed) }

    private func handle(_ event: HotkeyMachine.Event) {
        for effect in hotkey.handle(event) {
            switch effect {
            case .touch:
                send(.keyDown(micAllowed: true))
                handle(.touched)
            case .abandon: send(.keyAbandoned)
            case .press: send(.pressed(toggle: false, micAllowed: true))
            case .release: send(.released(hold: true))
            case .cancel: send(.shortcut(hold: true))
            default: break
            }
        }
    }

    private func send(_ event: DictationMachine.Event) {
        for effect in machine.handle(event) {
            switch effect {
            case .openMicrophone:
                test.yield {
                    dictation.microphone.open(input: nil, listener: MicListener(
                        samples: { _ in }, level: { _ in }, event: { _ in }))
                }
            case .closeMicrophone: dictation.microphone.close()
            default: break
            }
        }
    }
}

@MainActor
final class SettingsWindowTests: XCTestCase {
    private let mic = Mic()
    private let allowed = Flag()
    private var told: [Bool] = []
    private var shown: [Bool] = []
    private var defaults: UserDefaults!
    private var settings: Settings!
    private var test: LevelTest!
    private var news: DeviceNews!
    private var session: SettingsSession!

    override func setUp() async throws {
        _ = NSApplication.shared
        defaults = UserDefaults(suiteName: "SettingsWindowTests")
        defaults.removePersistentDomain(forName: "SettingsWindowTests")
        allowed.on = true
        settings = Settings(defaults: defaults, saving: false)
        test = inFront(limit: 30)
        news = DeviceNews { [unowned self] in told.append($0) }
        session = SettingsSession(settings: settings, test: test, news: news,
                                  hardware: AudioHardware(inputs: { [] }, defaultInput: { 1 }),
                                  permissionsShown: { [unowned self] in shown.append($0) },
                                  allAllowed: { [unowned self] in allowed.on })
    }

    override func tearDown() async throws {
        session.close()
        test.stop()
        defaults.removePersistentDomain(forName: "SettingsWindowTests")
    }

    /// The test run has no app in front.
    private func inFront(limit: TimeInterval) -> LevelTest {
        let test = LevelTest(microphone: mic.microphone, limit: limit)
        test.inFront = { true }
        return test
    }

    private func wait(_ seconds: TimeInterval = 0.1) async throws {
        try await Task.sleep(for: .seconds(seconds))
    }

    private func started() async throws {
        session.open(.audio)
        test.start(input: nil)
        try await wait()
        XCTAssertTrue(test.running)
        XCTAssertEqual(mic.running, 1)
    }

    private func assertStopped(_ why: String, line: UInt = #line) async throws {
        try await wait()
        XCTAssertFalse(test.running, why, line: line)
        XCTAssertEqual(mic.running, 0, why, line: line)
        XCTAssertEqual(test.level, 0, why, line: line)
    }

    func testEveryWayTheLevelTestStops() async throws {
        let ways: [(String, () -> Void)] = [
            ("second press", { self.test.stop() }),
            ("leaving the page", { self.settings.page = .general }),
            ("closing the window", { self.session.close() }),
            ("the app losing its place in front", {
                NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: NSApp)
            }),
            ("another microphone chosen", { self.settings.microphone = "other" }),
            ("a dictation starting", { self.test.yield {} }),
        ]
        for (why, stop) in ways {
            settings.microphone = nil
            try await started()
            stop()
            try await assertStopped(why)
        }
    }

    func testTheLevelTestStopsByItself() async throws {
        XCTAssertEqual(Config.Recording.levelTest, 30)
        test = inFront(limit: 0.3)
        test.start(input: nil)
        try await wait(0.05)
        XCTAssertTrue(test.running)
        try await wait(0.5)
        try await assertStopped("time limit")
    }

    /// The first test's time limit must not end the second.
    func testAnEarlierTimeLimitLeavesANewerTestAlone() async throws {
        test = inFront(limit: 0.4)
        test.start(input: nil)
        try await wait(0.25)
        test.stop()
        test.start(input: nil)
        try await wait(0.25)
        XCTAssertTrue(test.running)
    }

    func testAMicrophoneThatWillNotStartEndsTheTest() async throws {
        mic.startFails = true
        test.start(input: nil)
        try await assertStopped("failed")
    }

    func testATestNamesTheMicrophoneThatTookOverFromAChosenOne() async throws {
        test.start(input: "pods")
        try await wait(0.3)
        XCTAssertTrue(test.running)
        XCTAssertEqual(test.hearing, "Built-in Microphone")
        test.stop()
        XCTAssertNil(test.hearing)
    }

    func testTheLevelIsShownAndNothingElse() async throws {
        try await started()
        mic.speak(0.05)
        try await wait()
        XCTAssertEqual(test.level, 0.75, accuracy: 0.01)
    }

    func testNoTestStartsWhileADictationListens() async throws {
        test.dictating = { true }
        test.start(input: nil)
        try await wait()
        XCTAssertFalse(test.running)
        XCTAssertEqual(mic.opened, 0)
    }

    /// Pressed through Accessibility from another app.
    func testNoTestStartsWhileOroIsBehind() async throws {
        test.inFront = { false }
        test.start(input: nil)
        try await wait()
        XCTAssertFalse(test.running)
        XCTAssertEqual(mic.opened, 0)
    }

    func testATestPressedWhileTheHotkeyIsHeldDoesNotOutlastTheDictationsStart() async throws {
        let press = Press(test: test)
        press.key(down: true)
        XCTAssertEqual(press.dictation.opened, 1, "heard from key-down")
        test.start(input: nil)
        press.delayElapses()
        press.key(down: false)
        try await assertStopped("pressed while held")
    }

    func testATestRunningAtKeyDownStops() async throws {
        let press = Press(test: test)
        try await started()
        press.key(down: true)
        try await assertStopped("key down")
    }

    func testADroppedPressLetsTheTestWorkAgain() async throws {
        let drops: [(String, (Press) -> Void)] = [
            ("a quick tap", { $0.key(down: false) }),
            ("a shortcut before the delay", { $0.otherKey() }),
            ("a shortcut after the delay", { $0.delayElapses(); $0.otherKey() }),
        ]
        for (why, drop) in drops {
            let press = Press(test: test)
            press.key(down: true)
            drop(press)
            test.start(input: nil)
            try await wait()
            XCTAssertTrue(test.running, why)
            test.stop()
        }
    }

    /// The dictation's microphone is its own: it opens before the test closes, and hears it all.
    func testADictationDuringATestGetsTheMicrophoneAndAllItsSamples() async throws {
        let dictation = Mic(), taken = Taken()
        try await started()
        var testStillOpen = false
        test.yield {
            testStillOpen = test.running
            dictation.microphone.open(input: nil, listener: MicListener(
                samples: { taken.add($0) }, level: { _ in }, event: { _ in }))
        }
        XCTAssertTrue(testStillOpen, "the dictation waited for the test")
        try await assertStopped("dictation")
        for _ in 0..<10 { dictation.speak(0.3) }
        _ = dictation.opened  // behind the buffers on its queue
        XCTAssertEqual(taken.count, 5120)
        XCTAssertEqual(dictation.running, 1)
        dictation.microphone.close()
    }

    func testOpeningSettingsAndTheAudioPageOpensNoMicrophone() async throws {
        session.open(nil)
        session.open(.audio)
        let view = SettingsView(updater: Updater(), permissions: Permissions(), session: session)
        let windows = Windows()
        let window = windows.window("Settings", dress: SettingsView.dress) { view }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        try await wait(0.3)
        XCTAssertEqual(window.frame.size, Design.Prefs.window)
        XCTAssertEqual(mic.opened, 0)
        XCTAssertFalse(test.running)
        window.close()
    }

    /// A page taller than the window scrolls under its title, not over it.
    func testScrolledRowsStayBelowThePageTitle() async throws {
        let many = (1...14).map { AudioInput(id: "\($0)", device: AudioDeviceID($0), name: "Microphone \($0)", kind: .other) }
        let session = SettingsSession(settings: settings, test: test, news: news,
                                      hardware: AudioHardware(inputs: { many }, defaultInput: { 1 }),
                                      permissionsShown: { _ in }, allAllowed: { true })
        session.open(.audio)
        defer { session.close() }
        let view = SettingsView(updater: Updater(), permissions: Permissions(), session: session)
        let window = Windows().window("Settings", dress: SettingsView.dress) { view }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFront(nil)
        defer { window.close() }
        try await wait(0.5)
        let content = window.contentView!
        let scroll = try XCTUnwrap(SettingsPictures.pageScroll(in: content))
        // What AppKit will draw of the page on screen ends where the title's strip begins.
        XCTAssertLessThanOrEqual(scroll.convert(scroll.visibleRect, to: nil).maxY,
                                 Design.Prefs.window.height - Design.Prefs.titleStrip)
        let start = scroll.contentView.bounds.minY
        for part in [0.5, 1] {
            SettingsPictures.scroll(scroll, to: part)
            try await wait(0.3)
            XCTAssertGreaterThan(scroll.contentView.bounds.minY, start + 50, "the page did not scroll")        }
        // The end of the page, footer and all, is in sight.
        XCTAssertEqual(scroll.documentVisibleRect.maxY, scroll.documentView!.frame.maxY, accuracy: 1)
    }

    func testThePanelAndSettingsShareTheDeviceNews() {
        news.set(true)  // the panel
        session.open(nil)
        XCTAssertEqual(told, [true])
        session.close()
        XCTAssertEqual(told, [true], "the panel still listens")
        session.open(nil)
        news.set(false)
        XCTAssertEqual(told, [true], "Settings still listens")
        session.close()
        session.close()
        XCTAssertEqual(told, [true, false])
    }

    func testAClosedSessionChecksNoPermissionsAndHearsNothing() {
        session.open(nil)
        session.open(.model)  // a second open while the window is up
        session.close()
        XCTAssertEqual(shown, [true, true, false])
        XCTAssertEqual(told, [true, false])
    }

    func testThePageChosenOnOpening() {
        settings.page = .about
        session.open(nil)
        XCTAssertEqual(settings.page, .general, "a window just opened")
        settings.page = .about
        session.open(nil)
        XCTAssertEqual(settings.page, .about, "already open")
        session.open(.model)
        XCTAssertEqual(settings.page, .model)
        session.close()
        allowed.on = false
        session.open(nil)
        XCTAssertEqual(settings.page, .permissions, "something is missing")
        session.open(.model)
        XCTAssertEqual(settings.page, .model, "asked for")
    }

    func testTheBadgeCountsWhatIsMissing() {
        func missing(_ microphone: AVAuthorizationStatus, _ accessibility: AccessibilityState) -> Int {
            PermissionFacts(microphone: microphone, accessibility: accessibility, notice: nil).missing
        }
        XCTAssertEqual(missing(.authorized, .working), 0)
        XCTAssertEqual(missing(.denied, .working), 1)
        XCTAssertEqual(missing(.authorized, .allowedButHotkeyOff), 1)
        XCTAssertEqual(missing(.notDetermined, .notAllowed), 2)
    }

    /// The keys and values an installed Oro has saved.
    func testSavedSettingsReadBackUnchanged() {
        let saved: [String: Any] = [
            "mode": "toggle", "model": "v2", "holdDelay": 0.5, "languages": ["fr", "de"],
            "listenForWords": true, "pasteOnLateClick": false, "showPill": false, "microphone": "pods",
        ]
        saved.forEach { defaults.set($1, forKey: $0) }
        let before = defaults.dictionaryRepresentation()
        let settings = Settings(defaults: defaults, saving: true)
        XCTAssertEqual(settings.mode, .toggle)
        XCTAssertEqual(settings.model.rawValue, "v2")
        XCTAssertEqual(settings.holdDelay, 0.5)
        XCTAssertEqual(settings.languages.map(\.rawValue), ["fr", "de"])
        XCTAssertTrue(settings.listenForWords)
        XCTAssertFalse(settings.pasteOnLateClick)
        XCTAssertFalse(settings.showPill)
        XCTAssertEqual(settings.microphone, "pods")
        let session = SettingsSession(settings: settings, test: test, news: news, permissionsShown: { _ in },
                                      allAllowed: { true })
        session.open(.audio)
        session.close()
        for key in saved.keys {
            XCTAssertEqual(defaults.object(forKey: key) as? NSObject, before[key] as? NSObject, key)
        }
    }
}
