import AppKit
import Combine
import OroCore
import XCTest
@testable import Oro

private final class FakeScreen: PillScreen {
    var up = false
    func present() { up = true }
    func dismiss() { up = false }
}

final class PillTests: XCTestCase {
    private typealias Phase = OverlayModel.Phase

    private let screen = FakeScreen()
    private var said: [String] = []
    private lazy var overlay: Overlay = {
        let overlay = Overlay(screen: screen)
        overlay.announce = { [unowned self] in said.append($0) }
        return overlay
    }()

    private let levels = [CGFloat](repeating: 0.85, count: Stroke.count)

    // MARK: What is drawn

    func testEachStateHasItsStrokes() {
        let expected: [(Phase, PillGlyph)] = [
            (.listening, .wave), (.switched("USB Microphone"), .shortWave), (.resting(.writing), .lines),
            (.resting(.loading), .lines), (.resting(.keeping), .lines), (.message(.downloading, "Downloading model… 40%"), .lines),
            (.message(.done, "Pasted"), .tick), (.clickRequest, .ibeam), (.hotkeyPrompt, .exclamation),
            (.message(.attention, "Didn't hear anything"), .exclamation), (.message(.failed, "Download failed"), .exclamation),
        ]
        for (phase, glyph) in expected { XCTAssertEqual(phase.glyph, glyph, "\(phase)") }
    }

    func testTheWordsAndKeyCaps() {
        XCTAssertNil(Phase.listening.label)
        XCTAssertEqual(Phase.switched("USB Microphone").label, "Now using USB Microphone")
        XCTAssertEqual(Phase.clickRequest.label, "Click a text field to paste")
        XCTAssertEqual(Phase.clickRequest.spoken, "Click a text field to paste · Esc cancels")
        XCTAssertEqual(Phase.hotkeyPrompt.label, "Press the new hotkey")
        let model = OverlayModel()
        model.keyName = Hotkey.rightOption.capName
        model.show(.listening)
        XCTAssertEqual(model.keyCap, "⌥")
        model.show(.clickRequest)
        XCTAssertEqual(model.keyCap, "esc")
        model.show(.hotkeyPrompt)
        XCTAssertEqual(model.keyCap, "esc")
        model.show(.resting(.writing))
        XCTAssertNil(model.keyCap)
    }

    func testEveryStrokeHasAPartnerAllTheWay() {
        for from in PillGlyph.allCases {
            for to in PillGlyph.allCases {
                let a = Stroke.strokes(from, levels: levels), b = Stroke.strokes(to, levels: levels)
                XCTAssertEqual(a.count, 24)
                XCTAssertEqual(b.count, 24)
                for progress in [-1, 0, 0.25, 0.5, 0.99, 1, 2] {
                    let now = Stroke.between(a, b, progress)
                    XCTAssertEqual(now.count, 24, "\(from) to \(to)")
                    for s in now {
                        XCTAssertTrue([s.a.x, s.a.y, s.m.x, s.m.y, s.b.x, s.b.y, s.width].allSatisfy { $0.isFinite })
                        XCTAssertTrue((0...1).contains(s.opacity))
                        XCTAssertEqual(s.ink.sum(), 1, accuracy: 1e-9)
                        XCTAssertLessThanOrEqual(max(abs(s.a.x), abs(s.b.x)) + s.width / 2, Design.Glyph.canvas.width / 2)
                        XCTAssertLessThanOrEqual(max(abs(s.a.y), abs(s.b.y)) + s.width / 2, Design.Glyph.canvas.height / 2)
                    }
                }
                XCTAssertEqual(Stroke.between(a, b, 0), a)
                XCTAssertEqual(Stroke.between(a, b, 1), b)
                XCTAssertEqual(Stroke.between(a, b, 2), b, "no bounce")
            }
        }
    }

    func testTheWaveFollowsTheLevel() {
        let quiet = Stroke.strokes(.wave, levels: [CGFloat](repeating: 0, count: 24))
        let loud = Stroke.strokes(.wave, levels: levels)
        XCTAssertEqual(loud[11].b.y - loud[11].a.y + 2.5 - 0.01, 27, accuracy: 0.02, "the design's height at 0.85")
        XCTAssertLessThan(quiet[11].b.y, loud[11].b.y / 4)
        XCTAssertEqual(loud[0].opacity, Design.Opacity.waveEnd)
        XCTAssertEqual(loud[12].opacity, 1)

        let model = OverlayModel(), start = Date()
        model.show(.listening, now: start)
        model.shown = true
        model.push(0, now: start)
        XCTAssertFalse(model.moving, "silence after silence")
        model.push(0.9, now: start)
        XCTAssertTrue(model.moving)
        let later = start.addingTimeInterval(1)
        XCTAssertGreaterThan(model.strokes(at: later)[23].b.y, model.strokes(at: start)[23].b.y)
    }

    func testStrokesOnScreenMoveFromWhereTheyAre() {
        let model = OverlayModel(), start = Date()
        model.show(.listening, now: start)
        model.shown = true
        model.show(.message(.done, "Pasted"), now: start)
        XCTAssertTrue(model.moving)
        XCTAssertEqual(model.strokes(at: start), Stroke.strokes(.wave, levels: [CGFloat](repeating: 0, count: 24)))
        XCTAssertEqual(model.strokes(at: start.addingTimeInterval(0.25)), Stroke.strokes(.tick, levels: []))
        let hidden = OverlayModel()
        hidden.show(.message(.done, "Pasted"), now: start)
        XCTAssertFalse(hidden.moving, "a pill coming up is already in shape")
        XCTAssertEqual(hidden.strokes(at: start), Stroke.strokes(.tick, levels: []))
    }

    func testTheDrawingStandsStillWhenItCan() {
        func paused(_ shown: Bool, _ reduce: Bool, _ moving: Bool, _ glyph: PillGlyph) -> Bool {
            PillMotion.paused(shown: shown, reduceMotion: reduce, moving: moving, glyph: glyph)
        }
        XCTAssertFalse(paused(true, false, true, .tick), "on its way")
        XCTAssertFalse(paused(true, false, false, .lines), "writing never stops")
        XCTAssertTrue(paused(true, false, false, .tick), "still")
        XCTAssertTrue(paused(true, false, false, .wave), "silence")
        XCTAssertTrue(paused(false, false, true, .lines), "hidden")
        XCTAssertTrue(paused(true, true, true, .lines), "Reduce Motion")
    }

    func testTheWritingLinesLightInTurnAndTheRimRunsDown() {
        XCTAssertEqual(Stroke.lit(line: 0, at: 0.6), 1, accuracy: 1e-9)
        XCTAssertEqual(Stroke.lit(line: 1, at: 0.9), 1, accuracy: 1e-9, "0.3 s later")
        XCTAssertEqual(Stroke.lit(line: 0, at: 1.8), 0.28, accuracy: 1e-9)
        XCTAssertEqual(Stroke.lit(line: 5, at: 0), Stroke.lit(line: 5, at: 2.4), accuracy: 1e-9)
        let now = Date()
        XCTAssertEqual(PillMotion.remaining(until: now.addingTimeInterval(15), at: now, of: 15), 1)
        XCTAssertEqual(PillMotion.remaining(until: now.addingTimeInterval(5), at: now, of: 15), 1 / 3, accuracy: 1e-6)
        XCTAssertEqual(PillMotion.remaining(until: now.addingTimeInterval(-1), at: now, of: 15), 0)
    }

    // MARK: "Show floating overlay"

    /// Escape and the timers go by what the pill says, which the switch doesn't change.
    func testSwitchedOffThePillSaysTheSameAndIsNotDrawn() {
        let states: [(Phase, PillContent)] = [
            (.listening, .listening), (.resting(.writing), .resting(.writing)), (.resting(.loading), .resting(.loading)),
            (.resting(.keeping), .resting(.keeping)), (.clickRequest, .clickRequest), (.message(.done, "Pasted"), .message),
            (.message(.downloading, "Downloading model… 1%"), .downloading),
        ]
        for enabled in [true, false] {
            overlay.enabled = enabled
            for (phase, content) in states {
                overlay.show(phase)
                XCTAssertEqual(overlay.saying, phase)
                XCTAssertEqual(overlay.content, content, "enabled \(enabled)")
                XCTAssertEqual(screen.up, enabled, "\(phase)")
            }
            overlay.hide()
            XCTAssertEqual(overlay.content, .hidden)
            XCTAssertFalse(screen.up)
        }
    }

    /// Every change the model publishes redraws the pill, whether or not its timeline is paused.
    func testAPillThatIsHiddenOrStillIsNotRedrawn() {
        var redraws = 0
        let watch = overlay.model.objectWillChange.sink { redraws += 1 }
        defer { watch.cancel() }
        func take() {
            overlay.model.keyName = "⌥"
            overlay.show(.listening)
            for _ in 0..<5 { overlay.model.push(0.6) }
            overlay.show(.resting(.writing))
            overlay.model.clickEnds = Date()
            overlay.show(.clickRequest)
            overlay.hide()
        }
        overlay.enabled = false
        take()
        XCTAssertEqual(redraws, 0, "switched off")

        overlay.enabled = true
        overlay.show(.listening)
        redraws = 0
        for _ in 0..<5 { overlay.model.push(0) }
        XCTAssertEqual(redraws, 0, "silence")
        overlay.model.push(0.6)
        XCTAssertGreaterThan(redraws, 0)
        overlay.hide()
        redraws = 0
        overlay.model.push(0.9)
        XCTAssertEqual(redraws, 0, "hidden")
    }

    func testSwitchedOnDuringNowUsingTheWaveStartsAtRest() {
        overlay.show(.listening)
        for _ in 0..<5 { overlay.model.push(0.9) }
        overlay.hide()
        overlay.enabled = false
        overlay.show(.listening)
        overlay.show(.switched("AirPods"))
        overlay.enabled = true
        XCTAssertTrue(overlay.model.levels.allSatisfy { $0 == 0 })
    }

    func testSwitchedOnMidTakeThePillShowsWhatIsGoingOn() {
        overlay.enabled = false
        overlay.show(.listening)
        overlay.show(.resting(.writing))
        overlay.enabled = true
        XCTAssertEqual(overlay.model.phase, .resting(.writing))
        XCTAssertTrue(overlay.model.shown)
    }

    func testTheHotkeyPromptIsAlwaysDrawn() {
        overlay.enabled = false
        overlay.show(.hotkeyPrompt)
        XCTAssertTrue(screen.up)
        XCTAssertNil(overlay.problem, "it is on screen")
    }

    func testTheSwitchTakesEffectAtOnce() {
        var changes = 0
        overlay.show(.clickRequest)
        overlay.changed = { changes += 1 }
        XCTAssertNil(overlay.problem)
        overlay.enabled = false
        XCTAssertFalse(screen.up)
        XCTAssertEqual(overlay.problem, "Click a text field to paste · Esc cancels")
        overlay.enabled = true
        XCTAssertTrue(screen.up)
        XCTAssertNil(overlay.problem)
        XCTAssertEqual(changes, 2)
    }

    func testSwitchedOffTheIconShowsProblemsForAsLongAsTheyLast() {
        overlay.enabled = false
        overlay.show(.message(.failed, "Microphone unavailable"))
        XCTAssertEqual(overlay.problem, "Microphone unavailable")
        var look = menuBarLook(symbol: Brand.barsSymbol, listening: true, problem: overlay.problem)
        XCTAssertEqual(look.symbol, Brand.errorSymbol)
        XCTAssertFalse(look.listening)
        XCTAssertEqual(look.label, "Microphone unavailable")
        overlay.hide()
        look = menuBarLook(symbol: Brand.barsSymbol, listening: false, problem: overlay.problem)
        XCTAssertEqual(look.symbol, Brand.barsSymbol)
        XCTAssertEqual(look.label, Brand.name)
        for good in [Phase.listening, .switched("USB Microphone"), .resting(.writing), .message(.done, "Pasted"),
                     .message(.downloading, "Downloading model… 1%")] {
            overlay.show(good)
            XCTAssertNil(overlay.problem, "\(good)")
        }
        overlay.show(.message(.attention, "Didn't hear anything"))
        XCTAssertEqual(overlay.problem, "Didn't hear anything")
    }

    // MARK: The window

    @MainActor
    func testThePanelIsKeptWhileShownAgainAndDroppedOnceGone() async throws {
        _ = NSApplication.shared
        try XCTSkipIf(NSScreen.screens.isEmpty, "needs a display")
        let model = OverlayModel()
        model.show(.listening)
        let pill = PillPanel(model: model)
        pill.dismiss()
        XCTAssertNil(pill.panel, "nothing to take down")
        pill.present()
        let first = pill.panel
        XCTAssertEqual(first?.isVisible, true)
        pill.dismiss()
        pill.present()  // before it has gone
        try await settle(.milliseconds(500), until: { pill.panel == nil })
        XCTAssertTrue(pill.panel === first, "the dismissal it cut short leaves it up")
        XCTAssertEqual(pill.panel?.isVisible, true)
        pill.dismiss()
        try await settle(until: { pill.panel == nil })
        XCTAssertNil(pill.panel)
        model.show(.message(.done, "A much longer message that makes the pill wide"))
        pill.present()
        XCTAssertEqual(pill.panel?.isVisible, true)
        let wide = try XCTUnwrap(pill.panel?.frame.width)
        pill.dismiss()
        try await settle(until: { pill.panel == nil })
        XCTAssertNil(pill.panel)
        model.show(.listening)
        pill.present()
        XCTAssertLessThan(try XCTUnwrap(pill.panel?.frame.width), wide, "measured for what it says now")
        pill.dismiss()
        try await settle(until: { pill.panel == nil })
        XCTAssertNil(pill.panel)
    }

    // MARK: VoiceOver and messages

    func testAMessageIsAnnouncedOnce() {
        overlay.show(.listening)
        overlay.show(.message(.done, "Pasted"))
        overlay.show(.message(.done, "Pasted"))
        overlay.show(.message(.downloading, "Downloading model… 1%"))
        overlay.show(.message(.downloading, "Downloading model… 2%"))
        XCTAssertEqual(said, ["Pasted", "Downloading model… 1%"])
    }

    func testAMessageThatCoveredATakeGivesThePillBack() {
        XCTAssertEqual(PillContent.afterMessage(listening: true), .showListening)
        XCTAssertEqual(PillContent.afterMessage(listening: false), .free)
    }
}
