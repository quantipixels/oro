import AppKit
import XCTest
@testable import Oro

/// WCAG 2.x contrast of rose text, icons and status dots on Oro's windows.
/// The numbers below are fixed here on purpose, so a change to the app's
/// colours has to be a change to these tests too. They measure against the ends
/// of the old rose-to-plum window wash, which are darker than today's solid
/// windows in light and lighter in dark, so passing here passes there.
final class ContrastTests: XCTestCase {
    typealias RGB = (r: Double, g: Double, b: Double)

    private func channel(_ v: Double) -> Double {
        let c = v / 255
        return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
    }
    private func luminance(_ c: RGB) -> Double { 0.2126 * channel(c.r) + 0.7152 * channel(c.g) + 0.0722 * channel(c.b) }
    private func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
    private func ratio(_ a: RGB, _ b: RGB) -> Double { ratio(luminance(a), luminance(b)) }

    private let lightTop: RGB = (252, 228, 237)
    private let lightBottom: RGB = (225, 215, 222)
    private let oldRose: RGB = (240, 108, 155)   // #F06C9B
    private let newRose: RGB = (176, 18, 74)     // #B0124A

    private func resolved(_ color: NSColor, dark: Bool) -> RGB {
        var out: RGB = (0, 0, 0)
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let c = color.usingColorSpace(.sRGB)!
            out = ((c.redComponent * 255).rounded(), (c.greenComponent * 255).rounded(), (c.blueComponent * 255).rounded())
        }
        return out
    }

    private func near(_ a: RGB, _ b: RGB) -> Bool { abs(a.r - b.r) <= 1 && abs(a.g - b.g) <= 1 && abs(a.b - b.b) <= 1 }

    // The pill. Its glass can have anything behind it, so each check takes white, mid grey and
    // black, and takes the blur to pass the desktop through unchanged.
    private let desktops: [RGB] = [(255, 255, 255), (128, 128, 128), (0, 0, 0)]
    private let voice: [Bool: RGB] = [false: (0xD3, 0x26, 0x6A), true: (0xFF, 0x7D, 0xAA)]
    private let warn: [Bool: RGB] = [false: (0xB2, 0x50, 0x00), true: (0xFF, 0xB0, 0x4A)]

    private func over(_ top: RGB, _ alpha: Double, _ under: RGB) -> RGB {
        (top.r * alpha + under.r * (1 - alpha), top.g * alpha + under.g * (1 - alpha), top.b * alpha + under.b * (1 - alpha))
    }
    private func pill(dark: Bool, over desktop: RGB) -> RGB {
        dark ? over((26, 26, 31), 0.76, desktop) : over((250, 250, 252), 0.82, desktop)
    }
    private func text(dark: Bool, on fill: RGB) -> RGB {
        dark ? over((255, 255, 255), 0.9, fill) : over((0, 0, 0), 0.86, fill)
    }

    func testPillTextAndStrokesPassOverAnyDesktop() {
        for dark in [false, true] {
            for desktop in desktops {
                let fill = pill(dark: dark, over: desktop), place = "dark \(dark), over \(desktop.r)"
                XCTAssertGreaterThanOrEqual(ratio(text(dark: dark, on: fill), fill), 4.5, "text, \(place)")
                XCTAssertGreaterThanOrEqual(ratio(voice[dark]!, fill), 3, "wave, \(place)")
                XCTAssertGreaterThanOrEqual(ratio(warn[dark]!, fill), 3, "warn, \(place)")
            }
        }
    }

    func testRoseOnLightGlassOverALightDesktopReachesTextContrast() {
        XCTAssertGreaterThanOrEqual(ratio((0xD3, 0x26, 0x6A), pill(dark: false, over: (255, 255, 255))), 4.5)
    }

    func testAnyAccentIsMadeReadableOnThePill() {
        let accents: [RGB] = [(0, 122, 255), (255, 204, 0), (142, 142, 147), (247, 79, 158), (0, 0, 0), (255, 255, 255)]
        for accent in accents {
            let chosen = NSColor(srgbRed: accent.r / 255, green: accent.g / 255, blue: accent.b / 255, alpha: 1)
            for dark in [false, true] {
                let shown = resolved(Design.Colour.legible(chosen, dark: dark), dark: dark)
                for desktop in desktops {
                    XCTAssertGreaterThanOrEqual(ratio(shown, pill(dark: dark, over: desktop)), 2.98, "\(accent), dark \(dark)")
                }
            }
        }
        // One that already passes is left alone.
        let deep = NSColor(srgbRed: 0, green: 0.2, blue: 0.4, alpha: 1)
        XCTAssertTrue(resolved(Design.Colour.legible(deep, dark: false), dark: false) == (0, 51, 102))
    }

    // The menu-bar panel, over the same desktops.
    private func panel(dark: Bool, over desktop: RGB) -> RGB {
        over(dark ? (36, 36, 42) : (247, 247, 250), dark ? 0.83 : 0.8, desktop)
    }
    private func dim(dark: Bool, on fill: RGB) -> RGB {
        dark ? over((255, 255, 255), 0.62, fill) : over((0, 0, 0), 0.6, fill)
    }

    func testPanelTextAndWarningPassOverAnyDesktop() {
        for dark in [false, true] {
            for desktop in desktops {
                let fill = panel(dark: dark, over: desktop), place = "dark \(dark), over \(desktop.r)"
                XCTAssertGreaterThanOrEqual(ratio(text(dark: dark, on: fill), fill), 4.5, "text, \(place)")
                XCTAssertGreaterThanOrEqual(ratio(dim(dark: dark, on: fill), fill), 4.5, "notes, \(place)")
                XCTAssertGreaterThanOrEqual(ratio(warn[dark]!, fill), 3, "warning, \(place)")
                let picked = dark ? over((255, 255, 255), 0.075, fill) : over((0, 0, 0), 0.055, fill)
                XCTAssertGreaterThanOrEqual(ratio(text(dark: dark, on: picked), picked), 4.5, "picked row, \(place)")
            }
        }
    }

    func testWindowRosePassesTextContrastOnBothLightEnds() {
        XCTAssertGreaterThanOrEqual(ratio(newRose, lightTop), 4.6)
        XCTAssertGreaterThanOrEqual(ratio(newRose, lightBottom), 4.6)
    }

    func testTheMenuBarRoseIsUnchanged() {
        // The app's rose is 0.94, 0.42, 0.61, which is #F06C9B to within one step a channel.
        XCTAssertTrue(near(resolved(Brand.accent, dark: false), oldRose))
    }

    func testStatusRingsReachThreeToOneOnBothLightEnds() {
        let rings: [(Status, RGB)] = [
            (.listening, (176, 18, 74)), (.writing, (0x6E, 0x6E, 0x73)), (.downloading, (0x0E, 0x6E, 0x96)),
            (.attention, (0xA8, 0x52, 0x00)), (.failed, (0xC0, 0x26, 0x1E)), (.done, (0x1F, 0x7A, 0x34)),
        ]
        for (status, expected) in rings {
            XCTAssertTrue(resolved(status.lightRing, dark: false) == expected, "\(status) ring matches the tested value")
            XCTAssertGreaterThanOrEqual(ratio(expected, lightTop), 3, "\(status) on the top")
            XCTAssertGreaterThanOrEqual(ratio(expected, lightBottom), 3, "\(status) on the bottom")
        }
    }
}
