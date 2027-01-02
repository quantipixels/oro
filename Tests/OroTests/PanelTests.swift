import AppKit
import Combine
import OroCore
import OroMac
import XCTest
@testable import Oro

private final class FakeScreen: PanelScreen {
    var order: [String] = []
    weak var model: PanelModel?
    func present(_ model: PanelModel) {
        self.model = model
        order.append("present")
    }
    func dismiss() { order.append("dismiss") }
}

final class PanelTests: XCTestCase {
    private let screen = FakeScreen()
    private var listening: [Bool] = []
    private lazy var panel = MenuPanel(screen: screen) { [unowned self] in listening.append($0) }
    private let now = Date(timeIntervalSince1970: 1_800_000_000)  // 15 Jan 2027, 08:00 UTC

    private func state(_ count: Int = 3, header: PanelState.Header = .hint(verb: "Hold", key: "fn")) -> PanelState {
        var state = PanelState(header: header, entries: (0..<count).map { HistoryEntry(text: "take \($0)", date: now) }, now: now)
        state.inputs = [AudioInput(id: "built-in", device: 3, name: "Built-in", kind: .builtIn),
                        AudioInput(id: "usb", device: 7, name: "USB", kind: .other)]
        state.defaultInput = 3
        state.models = [.v3]
        return state
    }

    // MARK: Opening and closing

    /// Presses `hotkey` with the panel open, and says what happened in order.
    private func press(_ hotkey: Hotkey, toggle: Bool = false, delay: TimeInterval = 0) -> [String] {
        let listener = HotkeyListener(hotkey: hotkey)
        listener.setToggle(toggle)
        listener.delay = delay
        panel.close(before: listener, touched: { self.screen.order.append("touch") }, pressed: { self.screen.order.append("press") })
        panel.open(changes: Empty().eraseToAnyPublisher(), read: { self.state() }, act: { _ in })
        screen.order = []
        let modifier = hotkey == .rightOption
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: nil, virtualKey: hotkey.keyCode, keyDown: down)!
            event.type = modifier ? .flagsChanged : down ? .keyDown : .keyUp
            event.flags = modifier && down ? .maskAlternate : []
            event.timestamp = clock_gettime_nsec_np(CLOCK_UPTIME_RAW)
            _ = listener.handle(event.type, event)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))  // the delay, or the wait after a tap
        }
        XCTAssertFalse(panel.isOpen)
        return screen.order
    }

    func testTheHotkeyClosesThePanelBeforeTheTakeStarts() {
        let f5 = Hotkey(keyCode: 96, modifiers: 0, name: "F5")
        XCTAssertEqual(press(.rightOption, delay: 0.02), ["dismiss", "touch", "press"])
        XCTAssertEqual(press(.rightOption, toggle: true), ["dismiss", "touch", "press"])
        XCTAssertEqual(press(.rightOption), ["dismiss", "press"], "no delay, so no touch")
        XCTAssertEqual(press(f5, toggle: true), ["dismiss", "press"])
    }

    func testAClosedPanelKeepsNothingAndHearsNothing() {
        let changes = PassthroughSubject<Void, Never>()
        var reads = 0
        panel.open(changes: changes.eraseToAnyPublisher(), read: { reads += 1; return self.state() }, act: { _ in })
        XCTAssertNotNil(screen.model)
        XCTAssertTrue(panel.close())
        XCTAssertFalse(panel.close())
        XCTAssertNil(screen.model)
        XCTAssertEqual(listening, [true, false])
        changes.send()
        NotificationCenter.default.post(name: AudioHardware.changed, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(reads, 1)
    }

    func testAnOpenPanelUpdatesInPlace() {
        var count = 1
        panel.open(changes: Empty().eraseToAnyPublisher(), read: { self.state(count) }, act: { _ in })
        count = 2
        NotificationCenter.default.post(name: AudioHardware.changed, object: nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        XCTAssertEqual(screen.model?.state.entries.count, 2)
        XCTAssertEqual(screen.order, ["present"])
        panel.close()
    }

    func testThePanelStaysUnderTheIconAndOnItsScreen() {
        let visible = NSRect(x: 0, y: 0, width: 1000, height: 700)
        let size = CGSize(width: Design.Panel.width + 2 * Design.Panel.side, height: 500)
        func surface(iconAt x: CGFloat) -> NSRect {
            let icon = NSRect(x: x, y: 700, width: 24, height: 24)
            return PanelWindow.surface(in: PanelWindow.frame(size: size, under: icon, on: visible))
        }
        XCTAssertEqual(surface(iconAt: 488).midX, 500)
        XCTAssertEqual(surface(iconAt: 488).maxY, 700 - Design.Panel.below)
        XCTAssertEqual(surface(iconAt: 980).maxX, 1000 - Design.Panel.screenMargin)
        XCTAssertEqual(surface(iconAt: 0).minX, Design.Panel.screenMargin)
        XCTAssertEqual(surface(iconAt: 488).width, Design.Panel.width)
    }

    // MARK: Keys

    func testArrowsAndReturnReachEveryRow() {
        var asked: [PanelAction] = []
        let model = PanelModel(state: state(), act: { asked.append($0) })
        func press(_ code: UInt16, shift: Bool = false) { XCTAssertTrue(model.key(code, characters: "", command: false, shift: shift)) }
        press(36)
        XCTAssertEqual(asked, [], "nothing picked, nothing done")
        var seen: [PanelAction] = []
        for _ in model.state.actions(open: nil) {
            press(125)
            seen.append(model.selected!)
        }
        XCTAssertEqual(seen, model.state.actions(open: nil))
        press(48)
        XCTAssertEqual(model.selected, .copyLast, "round to the top")
        press(48, shift: true)
        XCTAssertEqual(model.selected, .more)
        press(126)
        XCTAssertEqual(model.selected, .settings)
        model.selected = .microphones
        press(36)
        XCTAssertEqual(model.open, .microphones)
        press(125)
        XCTAssertEqual(model.selected, .microphone(nil))
        press(125)
        press(125)
        press(49)
        XCTAssertEqual(asked, [.microphone("usb")])
        model.selected = .microphones
        press(76)
        XCTAssertNil(model.open)
        model.selected = .models
        press(36)
        XCTAssertEqual(model.state.actions(open: model.open).suffix(5), [.models, .model(.v3), .moreModels, .settings, .more])
    }

    func testThePanelsKeys() {
        var asked: [PanelAction] = []
        let model = PanelModel(state: state(), act: { asked.append($0) })
        for key in [",", "y", "q", "w"] { XCTAssertTrue(model.key(0, characters: key, command: true, shift: false)) }
        XCTAssertTrue(model.key(53, characters: "", command: false, shift: false))
        XCTAssertEqual(asked, [.settings, .showAll, .quit, .close, .close])
        XCTAssertFalse(model.key(0, characters: "v", command: true, shift: false))
        XCTAssertFalse(model.key(0, characters: "a", command: false, shift: false))
    }

    // MARK: What it says

    func testTheHeaderInEachState() {
        func header(mic: Bool = true, ax: AccessibilityState = .working, ready: Bool = true,
                    mode: Mode = .hold, key: String = "Right ⌥") -> PanelState.Header {
            PanelState.header(micAllowed: mic, accessibility: ax, ready: ready, status: "Loading X…", mode: mode, key: key)
        }
        XCTAssertEqual(header(), .hint(verb: "Hold", key: "right ⌥"))
        XCTAssertEqual(header(mode: .toggle, key: "fn"), .hint(verb: "Press", key: "fn"))
        XCTAssertEqual(header(ready: false), .status("Loading X…"))
        let paste = "\(Brand.name) can’t paste yet", hear = "\(Brand.name) can’t hear you yet"
        XCTAssertEqual(header(ax: .notAllowed, ready: false), .blocked(title: paste, detail: "Accessibility is turned off"))
        XCTAssertEqual(header(ax: .allowedButHotkeyOff), .blocked(title: paste, detail: "Hotkey isn’t running"))
        XCTAssertEqual(header(ax: .trustedButCantPost), .blocked(title: paste, detail: "Can’t post paste shortcuts"))
        XCTAssertEqual(header(mic: false), .blocked(title: hear, detail: "Microphone is turned off"))
        XCTAssertEqual(header(mic: false, ax: .notAllowed), .blocked(title: paste, detail: "Accessibility is turned off"))
        XCTAssertEqual(state(header: header(mic: false)).actions(open: nil).first, .fix)
    }

    func testAChosenMicrophoneThatIsGoneShowsWhatIsInUse() {
        var state = state()
        XCTAssertEqual(state.inUse?.name, "Built-in")
        XCTAssertNil(state.filled)
        state.chosen = "usb"
        XCTAssertEqual(state.inUse?.name, "USB")
        XCTAssertEqual(state.filled, "usb")
        state.inputs.removeLast()
        XCTAssertEqual(state.inUse?.name, "Built-in")
        XCTAssertNil(state.filled, "Automatic is what is in use")
        XCTAssertEqual(state.chosen, "usb")
    }

    func testAgesAtTheirEdges() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        func age(_ ago: TimeInterval) -> String {
            ageLabel(now.addingTimeInterval(-ago), now: now, calendar: calendar, locale: Locale(identifier: "en_GB"))
        }
        XCTAssertEqual(age(-5), "now")
        XCTAssertEqual(age(59), "now")
        XCTAssertEqual(age(60), "1 min")
        XCTAssertEqual(age(3599), "59 min")
        XCTAssertEqual(age(3600), "07:00")
        XCTAssertEqual(age(8 * 3600), "00:00")
        XCTAssertEqual(age(8 * 3600 + 1), "Yesterday")
        XCTAssertEqual(age(32 * 3600), "Yesterday")
        XCTAssertEqual(age(32 * 3600 + 1), "Wed")
        XCTAssertEqual(age(6 * 86_400), "Sat")
        XCTAssertEqual(age(7 * 86_400), "8 Jan")
    }

    func testTheLastDictationsAge() {
        for (ago, said) in [(0.0, "just now"), (180, "3 min ago")] {
            var state = state(1)
            state.entries = [HistoryEntry(text: "a", date: now.addingTimeInterval(-ago))]
            XCTAssertEqual(state.lastAge, said)
        }
    }

    /// Everything the old menu could do, and where it is now.
    func testEveryActionOfTheOldMenuIsStillThere() {
        var full = state(9)
        full.update = "9.9"
        full.version = "1.0"
        let rows = full.actions(open: nil)
        XCTAssertEqual(rows.filter { if case .copy = $0 { true } else { false } }.count, 4)
        for action in [PanelAction.copyLast, .showAll, .settings, .more] { XCTAssertTrue(rows.contains(action), "\(action)") }
        XCTAssertEqual(full.more.compactMap(\.action), [.installUpdate, .editWords, .whatsNew, .checkForUpdates, .quit])
        XCTAssertTrue(full.more.contains { $0.title == "\(Brand.name) 1.0" })
        XCTAssertEqual(full.more.first?.title, "Install \(Brand.name) 9.9…")
        full.updating = "Downloading…"
        XCTAssertEqual(full.more.compactMap(\.action), [.editWords, .whatsNew, .quit])
        XCTAssertEqual(state(0).actions(open: nil), [.microphones, .models, .settings, .more])
    }

    // MARK: Paste Again

    private final class Desk {
        var clock: TimeInterval = 0
        var focus: [pid_t?] = []
        var looks = 0
        var boxless = 0  // how many of the first looks find no editable box
        var isFallback = false
        var steps: PasteAgain.Steps {
            PasteAgain.Steps(own: 1, now: { self.clock }, read: { done in
                let app = self.focus.count > self.looks ? self.focus[self.looks] : self.focus.last ?? nil
                self.looks += 1
                done(app.map { Focus(element: AXUIElementCreateApplication($0), app: $0, editable: self.looks > self.boxless, secure: .no,
                                     native: false, place: nil, window: nil, title: nil, isFallback: self.isFallback) })
            }, later: { work in
                self.clock += 0.125
                work()
            })
        }
    }

    func testPasteAgainWaitsForFocusToLeaveOro() {
        let desk = Desk()
        desk.focus = [1, 1, nil, 42]
        var given: [pid_t?] = []
        PasteAgain.run(desk.steps) { given.append($0?.app) }
        XCTAssertEqual(given, [42])
        XCTAssertEqual(desk.looks, 4)
    }

    /// With no box it delivers to none, and the paster then keeps the text on the clipboard.
    func testPasteAgainGivesUpInABoundedTime() {
        let desk = Desk()
        desk.focus = [1]
        var given: [pid_t?] = []
        PasteAgain.run(desk.steps) { given.append($0?.app) }
        XCTAssertEqual(given, [nil])
        XCTAssertEqual(desk.clock, Config.PasteAgain.wait)
        XCTAssertEqual(desk.looks, 9)
    }

    func testPasteAgainPastesIntoNoAppButTheOneItWentBackTo() {
        let desk = Desk()
        desk.focus = [1, 3]  // another app's box is clicked while ours is slow to come forward
        var given: [pid_t?] = []
        PasteAgain.run(desk.steps, to: 2) { given.append($0?.app) }
        XCTAssertEqual(given, [nil])
        XCTAssertEqual(desk.clock, Config.PasteAgain.wait)

        desk.focus = [1, 3, 2]
        desk.looks = 0
        PasteAgain.run(desk.steps, to: 2) { given.append($0?.app) }
        XCTAssertEqual(given, [nil, 2])
    }

    func testPasteAgainWaitsForTheAppItWentBackToToHaveABox() {
        let desk = Desk()
        desk.focus = [2]
        desk.boxless = 2
        var given: [Bool?] = []
        PasteAgain.run(desk.steps, to: 2) { given.append($0?.editable) }
        XCTAssertEqual(given, [true])
        XCTAssertEqual(desk.looks, 3)
    }

    /// The panel names no app: on a non-editable/fallback read it waits up to settled (750 ms) for cold Electron.
    func testPasteAgainFromThePanelWaitsUntilSettledOnFallback() {
        let desk = Desk()
        desk.focus = [2]
        desk.boxless = 9
        desk.isFallback = true
        var given: [Bool?] = []
        PasteAgain.run(desk.steps) { given.append($0?.editable) }
        XCTAssertEqual(given, [false])
        XCTAssertEqual(desk.clock, Config.PasteAgain.settled)
    }
}
