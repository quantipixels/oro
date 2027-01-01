import AppKit
import SwiftUI

/// The sizes, colours, opacities and timings Oro's screens are built from.
/// Views use these names instead of raw numbers or colours; build.sh and CI
/// fail if one slips in. Brand/design-system.html explains when to use each one.
/// Brand.swift holds identity (name, icon, sounds); this file holds layout.
enum Design {
    /// Gaps and padding on a 4-point grid. The closer two things are related,
    /// the smaller the gap.
    enum Space {
        static let xxs: CGFloat = 2   // inside one list row
        static let xs: CGFloat = 4    // a line and its caption
        static let s: CGFloat = 8     // items side by side
        static let m: CGFloat = 12    // a window's edge and its controls
        static let l: CGFloat = 16    // the pill's sides
        static let xl: CGFloat = 24   // unrelated groups
        static let screenInset: CGFloat = 28  // the pill above the Dock
        static let pill: CGFloat = 11   // between the pill's parts
        static let keyCap: CGFloat = 6  // a key cap's sides
    }

    /// Fixed sizes of things that must not change with their content.
    enum Size {
        static let pillHeight: CGFloat = 42
        static let hairline: CGFloat = 0.5   // the line around the pill
        static let rim: CGFloat = 0.75       // the light on the pill's edge
        static let accentRim: CGFloat = 1.5  // the click request's timer
        static let keyCap = CGSize(width: 26, height: 21)  // at least this wide
        static let keyCapRadius: CGFloat = 6
        static let dot: CGFloat = 8          // the status dot
        static let picture = CGSize(width: 440, height: 150)  // one pill in --render-settings
        static let progress: CGFloat = 120   // a model download bar
        static let historyMin = CGSize(width: 440, height: 380)
        static let history = CGSize(width: 560, height: 520)  // as it first opens
    }

    /// Windows are solid and follow light and dark mode. Controls take the Mac's own accent.
    enum Colour {
        static let secondary = Color.secondary   // captions, dates, status lines
        static let settingsAccent = Color.accentColor  // Settings' tick and sidebar symbols

        /// Behind History and Settings.
        static let windowFill = adaptive(NSColor(srgbRed: 0xF5 / 255, green: 0xF5 / 255, blue: 0xF7 / 255, alpha: 1),
                                         NSColor(srgbRed: 0x1F / 255, green: 0x1F / 255, blue: 0x23 / 255, alpha: 1))
        static let window = Color(nsColor: windowFill)
        // Settings' sidebar and groups are white over the window.
        static let sidebar = both(.white.withAlphaComponent(Opacity.sidebarLight), .white.withAlphaComponent(Opacity.sidebarDark))
        static let group = both(.white.withAlphaComponent(Opacity.groupLight), .white.withAlphaComponent(Opacity.groupDark))
        static let groupEdge = both(.black.withAlphaComponent(Opacity.groupEdgeLight), .white.withAlphaComponent(Opacity.groupEdgeDark))
        static let track = ink(Opacity.trackLight, Opacity.trackDark)   // a meter's unlit bars
        static let badge = Color(nsColor: NSColor(srgbRed: 1, green: 0x3B / 255, blue: 0x30 / 255, alpha: 1))
        static let allowed = both(Status.done.lightRing, .systemGreen)

        // The pill: light and dark glass, following the Mac's appearance.
        static let voiceLight = NSColor(srgbRed: 0xD3 / 255, green: 0x26 / 255, blue: 0x6A / 255, alpha: 1)
        static let voiceDark = NSColor(srgbRed: 0xFF / 255, green: 0x7D / 255, blue: 0xAA / 255, alpha: 1)
        static let warnLight = NSColor(srgbRed: 0xB2 / 255, green: 0x50 / 255, blue: 0, alpha: 1)
        static let warnDark = NSColor(srgbRed: 0xFF / 255, green: 0xB0 / 255, blue: 0x4A / 255, alpha: 1)
        static let glassLight = NSColor(srgbRed: 250 / 255, green: 250 / 255, blue: 252 / 255, alpha: 1)
        static let glassDark = NSColor(srgbRed: 26 / 255, green: 26 / 255, blue: 31 / 255, alpha: 1)

        /// One value in light appearance and another in dark.
        static func adaptive(_ light: NSColor, _ dark: NSColor) -> NSColor {
            NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light }
        }
        private static func both(_ light: NSColor, _ dark: NSColor) -> Color { Color(nsColor: adaptive(light, dark)) }
        private static func ink(_ light: Double, _ dark: Double) -> Color {
            both(.black.withAlphaComponent(light), .white.withAlphaComponent(dark))
        }

        /// Stands in for a desktop behind the pill in --render-settings.
        static func backdrop(bright: Bool) -> LinearGradient {
            let ends: [(CGFloat, CGFloat, CGFloat)] = bright ? [(253, 248, 236), (228, 220, 196)] : [(24, 92, 120), (9, 42, 58)]
            return LinearGradient(colors: ends.map { Color(nsColor: NSColor(srgbRed: $0.0 / 255, green: $0.1 / 255, blue: $0.2 / 255, alpha: 1)) },
                                  startPoint: .topLeading, endPoint: .bottomTrailing)
        }
        static let voice = both(voiceLight, voiceDark)
        static let warn = both(warnLight, warnDark)
        static let pillText = ink(Opacity.textLight, Opacity.textDark)
        /// The person's own accent, deepened or lifted only as far as the pill needs.
        static let accent = Color(nsColor: NSColor(name: nil) { appearance in
            var chosen = NSColor.controlAccentColor
            appearance.performAsCurrentDrawingAppearance { chosen = chosen.usingColorSpace(.sRGB) ?? chosen }
            return legible(chosen, dark: appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua)
        })
        /// In the order of a stroke's inks.
        static let inks = [voice, pillText, accent, warn]
        static let pillFill = both(glassLight.withAlphaComponent(Opacity.pillLight), glassDark.withAlphaComponent(Opacity.pillDark))
        static let pillOpaque = both(glassLight, glassDark)
        static let hairline = both(.black.withAlphaComponent(Opacity.hairlineLight), .black.withAlphaComponent(Opacity.hairlineDark))
        /// Light catching the pill's edge.
        static let rim = LinearGradient(
            stops: [rimStop(\.bright, 0), rimStop(\.soft, 0.32), rimStop(\.soft, 0.68), rimStop(\.bright, 1)],
            startPoint: UnitPoint(x: 0.3, y: 0), endPoint: UnitPoint(x: 0.7, y: 1))
        private static func rimStop(_ part: KeyPath<(bright: Double, soft: Double), Double>, _ at: CGFloat) -> Gradient.Stop {
            Gradient.Stop(color: both(.white.withAlphaComponent(Opacity.rimLight[keyPath: part]),
                                      .white.withAlphaComponent(Opacity.rimDark[keyPath: part])), location: at)
        }
        static let keyCap = ink(Opacity.keyCapLight, Opacity.keyCapDark)
        /// A pressed key: shaded along its top.
        static let keyCapEdge = LinearGradient(colors: [keyCap, Color.clear], startPoint: .top, endPoint: .center)
        static let keyCapRaised = both(.white, .white.withAlphaComponent(Opacity.keyCapDark))
        static let keyCapRaisedEdge = LinearGradient(colors: [keyCap, ink(Opacity.keyCapLip, Opacity.hairlineDark)],
                                                     startPoint: .center, endPoint: .bottom)

        // The menu-bar panel. Its text, rim and edge are the pill's.
        static let panelFill = both(NSColor(srgbRed: 247 / 255, green: 247 / 255, blue: 250 / 255, alpha: Opacity.panelLight),
                                    NSColor(srgbRed: 36 / 255, green: 36 / 255, blue: 42 / 255, alpha: Opacity.panelDark))
        static let panelOpaque = both(NSColor(srgbRed: 247 / 255, green: 247 / 255, blue: 250 / 255, alpha: 1),
                                      NSColor(srgbRed: 36 / 255, green: 36 / 255, blue: 42 / 255, alpha: 1))
        static let dim = ink(Opacity.dimLight, Opacity.dimDark)   // ages, notes, values
        static let divider = ink(Opacity.divider, Opacity.divider)
        static let hover = ink(Opacity.hoverLight, Opacity.hoverDark)
        static let strong = ink(Opacity.strongLight, Opacity.strongDark)
        static let button = both(.white, .white.withAlphaComponent(Opacity.buttonDark))
        static let buttonEdge = both(.black.withAlphaComponent(Opacity.buttonEdgeLight), .white.withAlphaComponent(Opacity.buttonEdgeDark))
        static let field = hover   // a pop-up button's and the hotkey field's grey
        static let onAccent = Color.white
        /// The person's own accent, deepened only as far as a white glyph on it needs.
        static let accentFill = Color(nsColor: NSColor(name: nil) { appearance in
            var chosen = NSColor.controlAccentColor
            appearance.performAsCurrentDrawingAppearance { chosen = chosen.usingColorSpace(.sRGB) ?? chosen }
            return legible(chosen, dark: false)
        })

        /// `colour` if it reaches 3:1 on the pill over the worst desktop for it (black behind light
        /// glass, white behind dark), or else the nearest mix towards black or white that does.
        static func legible(_ colour: NSColor, dark: Bool) -> NSColor {
            let glass = dark ? glassDark : glassLight, alpha = dark ? Opacity.pillDark : Opacity.pillLight
            let behind: CGFloat = dark ? 1 : 0
            func luminance(_ parts: [CGFloat]) -> CGFloat {
                zip(parts, [0.2126, 0.7152, 0.0722]).reduce(0) { sum, part in
                    sum + part.1 * (part.0 <= 0.03928 ? part.0 / 12.92 : pow((part.0 + 0.055) / 1.055, 2.4))
                }
            }
            let under = luminance([glass.redComponent, glass.greenComponent, glass.blueComponent]
                .map { $0 * alpha + behind * (1 - alpha) })
            // Mixed by hand: NSColor's own blend leaves sRGB, where the ratio is measured.
            guard let start = colour.usingColorSpace(.sRGB) else { return colour }
            let parts = [start.redComponent, start.greenComponent, start.blueComponent]
            var mixed = parts
            for step in 0...20 {
                let amount = CGFloat(step) / 20
                mixed = parts.map { $0 + (behind == 1 ? 1 - $0 : -$0) * amount }
                let over = luminance(mixed)
                if (max(over, under) + 0.05) / (min(over, under) + 0.05) >= 3 { break }
            }
            return NSColor(srgbRed: mixed[0], green: mixed[1], blue: mixed[2], alpha: 1)
        }

        /// A stroke's colour: the inks in the amounts given.
        static func mix(_ inks: [Color.Resolved], _ amounts: SIMD4<Double>, opacity: Double) -> Color {
            var red: Float = 0, green: Float = 0, blue: Float = 0, alpha: Float = 0
            for (i, ink) in inks.enumerated() where amounts[i] > 0 {
                let amount = Float(amounts[i])
                red += ink.linearRed * amount
                green += ink.linearGreen * amount
                blue += ink.linearBlue * amount
                alpha += ink.opacity * amount
            }
            return Color(.sRGBLinear, red: Double(red), green: Double(green), blue: Double(blue), opacity: Double(alpha) * opacity)
        }
    }

    /// How see-through things are. 1 is solid.
    enum Opacity {
        /// The pill's fill, high enough that its text reaches 4.5:1 and its strokes 3:1 whatever
        /// is behind the glass, if its blur lets that through unchanged (ContrastTests).
        static let pillLight = 0.82
        static let pillDark = 0.76
        static let textLight = 0.86
        static let textDark = 0.9
        static let hairlineLight = 0.16
        static let hairlineDark = 0.6
        static let rimLight = (bright: 0.95, soft: 0.25)
        static let rimDark = (bright: 0.46, soft: 0.06)
        static let keyCapLight = 0.09
        static let keyCapDark = 0.12
        static let keyCapLip = 0.25  // under a raised cap, on light glass
        static let shadowLight = 0.38
        static let shadowDark = 0.7
        static let contact = 0.14      // the small shadow close under the pill
        static let waveEnd = 0.62      // the bars at both ends of the wave
        static let lineLow = 0.28      // a writing line between turns
        static let pulseLow = 0.35     // the dim end of a pulsing dot
        static let iconShadow = 0.3
        static let disabled = 0.4     // a button that can't be pressed
        static let glow = 0.34         // rose light under the pill while listening
        /// The menu-bar panel's fill: the design's .72 and .66, raised until its text reaches 4.5:1
        /// and its warning 3:1 over a black or white desktop (ContrastTests).
        static let panelLight = 0.8
        static let panelDark = 0.83
        static let dimLight = 0.6
        static let dimDark = 0.62
        static let divider = 0.1
        static let hoverLight = 0.055
        static let hoverDark = 0.075
        static let strongLight = 0.09
        static let strongDark = 0.13
        static let buttonDark = 0.14
        static let buttonEdgeLight = 0.14
        static let buttonEdgeDark = 0.06
        static let sidebarLight = 0.62
        static let sidebarDark = 0.055
        static let groupLight = 0.88
        static let groupDark = 0.05
        static let groupEdgeLight = 0.055
        static let groupEdgeDark = 0.05
        static let trackLight = 0.13
        static let trackDark = 0.17
    }

    enum Font {
        static let pill = SwiftUI.Font.system(size: 13.5, weight: .medium)
        static let keyCap = SwiftUI.Font.system(size: 13, weight: .medium)
        static let escCap = SwiftUI.Font.system(size: 11.5, weight: .medium)
        static let panel = SwiftUI.Font.system(size: 13)
        static let sidebarIcon = SwiftUI.Font.system(size: 14)
        static let panelTitle = SwiftUI.Font.system(size: 13, weight: .semibold)
        static let panelNote = SwiftUI.Font.system(size: 11.5)
        static let panelHeading = SwiftUI.Font.system(size: 11.5, weight: .semibold)
        static let panelLast = SwiftUI.Font.system(size: 14)
        static let chevron = SwiftUI.Font.system(size: 11, weight: .semibold)
        static let glyph = SwiftUI.Font.system(size: 14)   // the panel's symbols
        static let pageTitle = SwiftUI.Font.system(size: 15, weight: .semibold)
        static let appName = SwiftUI.Font.system(size: 24, weight: .bold)
        static let badge = SwiftUI.Font.system(size: 11, weight: .semibold)
    }

    /// The Settings window's measures, in points.
    enum Prefs {
        static let window = CGSize(width: 706, height: 528)
        static let sidebar: CGFloat = 204
        static let sidebarInset: CGFloat = 8
        static let sidebarRadius: CGFloat = 13
        static let sidebarTop: CGFloat = 36   // the list adds 10, so rows start 46 down
        /// The design's 32-point row and its 2-point gap in one: SwiftUI's list takes no gap.
        static let sidebarRow: CGFloat = 34
        static let sidebarIcon: CGFloat = 17
        static let sidebarGap: CGFloat = 9
        static let fieldRadius: CGFloat = 7
        static let fieldLead: CGFloat = 10    // a pop-up button's words
        static let fieldTrail: CGFloat = 8    // and its arrows
        static let hotkeyField: CGFloat = 92  // at least
        static let badge: CGFloat = 16
        static let titleStrip: CGFloat = 50
        static let padding: CGFloat = 20
        static let groupGap: CGFloat = 12
        static let groupRadius: CGFloat = 12
        static let row: CGFloat = 40          // at least
        static let rowPadding: CGFloat = 8
        static let rowSide: CGFloat = 11      // also a hairline's inset
        static let tick: CGFloat = 20
        static let bars = 16
        static let bar = CGSize(width: 7, height: 13)
        static let barGap: CGFloat = 3
        static let icon: CGFloat = 96         // the app icon's tile on About
        static let iconArt = icon * 1024 / 824  // `Brand.writeIcon` leaves a margin round the tile
        static let aboutTop: CGFloat = 119
    }

    /// The menu-bar panel's measures, in points.
    enum Panel {
        static let width: CGFloat = 328
        static let padding: CGFloat = 6      // the edge and a row's highlight
        static let inset: CGFloat = 10       // a highlight and its words
        static let radius: CGFloat = 18
        static let header: CGFloat = 32
        static let alert: CGFloat = 46       // the header when a permission is missing
        static let row: CGFloat = 28
        static let choice: CGFloat = 34      // a microphone or model
        static let rowRadius: CGFloat = 9
        static let icon: CGFloat = 26
        static let iconGap: CGFloat = 9
        static let button: CGFloat = 24
        static let buttonInset: CGFloat = 11
        static let buttonGap: CGFloat = 5
        static let chevronGap: CGFloat = 12
        static let chevron: CGFloat = 12
        static let divider: CGFloat = 1
        static let dividerRoom: CGFloat = 5.5
        static let lastLines = 4
        static let lastSpacing: CGFloat = 3  // 14 pt words on lines 1.42 apart
        static let lastGap: CGFloat = 11     // the words and their buttons
        static let heading: CGFloat = 29
        static let emptyTop: CGFloat = 12
        static let emptyBottom: CGFloat = 16
        static let below: CGFloat = 6        // under the menu bar
        static let screenMargin: CGFloat = 8
        /// Room in the window round the panel for its shadow.
        static let side: CGFloat = 44
        static let bottom: CGFloat = 72
    }

    /// The History window's measures, in points. A List insets a row 16; its highlight is drawn 10 in.
    enum HistoryList {
        static let inset: CGFloat = 10       // the window's edge and a row's highlight
        static let side: CGFloat = 4         // added to the List's own, so words start 20 in
        static let row: CGFloat = 8          // above and below a row's words
        static let gap: CGFloat = 14         // the words and the time
        static let lineSpacing: CGFloat = 2  // 13 pt words on 18 pt lines
        static let headingTop: CGFloat = 10
        static let headingBottom: CGFloat = 6
        static let problemSide: CGFloat = 20
    }

    enum Motion {
        static let level: TimeInterval = 0.08   // the wave's bars; fast enough to follow speech
        static let morph: TimeInterval = 0.25   // strokes moving from one shape to the next
        static let frame: TimeInterval = 1.0 / 60
        static let rimFrame: TimeInterval = 1.0 / 30  // the rim moves about a point a frame
        static let writing: TimeInterval = 2.4        // one pass of the writing lines
        static let writingStep: TimeInterval = 0.3    // between one line lighting and the next
        static let pulse = Animation.easeInOut(duration: 0.6).repeatForever()
        static let flash: TimeInterval = 1.5   // how long a message stays up
        static let pasted: TimeInterval = 1
        static let tone: TimeInterval = 0.3    // the start tone plays before other sound is muted
        /// The pill rises into place and sinks back the same way, without bounce.
        static let appear: TimeInterval = 0.22
        static let rise = Space.s
        static let glowRoom: CGFloat = 44  // the glow and shadow end within this; less clips them square
    }

    /// The pill's strokes, each shape in its own box, with points from the box's top left.
    enum Glyph {
        /// The wave's bar heights when heard at `1 - quiet`.
        static let rest: [CGFloat] = [4, 7, 5, 10, 8, 14, 11, 19, 13, 23, 17, 27, 21, 25, 15, 20, 12, 16, 9, 12, 6, 9, 5, 4]
        static let shortWave = 4..<18   // the bars kept beside a label
        static let fadedEnds = 5
        static let quiet: CGFloat = 0.15  // what is left of a bar's height in silence
        static let barWidth: CGFloat = 2.5
        static let barGap: CGFloat = 2.2
        static let waveHeight: CGFloat = 30
        /// A round cap needs a length to show as a dot.
        static let dotLength: CGFloat = 0.005
        static let line: CGFloat = 2.6
        static let ibeamLine: CGFloat = 1.9
        static let exclamationLine: CGFloat = 2.9
        static let linesBox = CGSize(width: 62, height: 14)
        static let tickBox = CGSize(width: 18, height: 16)
        static let ibeamBox = CGSize(width: 10, height: 20)
        static let exclamationBox = CGSize(width: 6, height: 18)
        static let lines: [[CGPoint]] = [(2, 2.5, 14), (24, 2.5, 8), (40, 2.5, 20), (2, 11.5, 8), (18, 11.5, 21), (47, 11.5, 7)]
            .map { x, y, length in [CGPoint(x: x, y: y), CGPoint(x: x + length, y: y)] }
        static let tick = [[CGPoint(x: 1.8, y: 8.6), CGPoint(x: 7, y: 13.8), CGPoint(x: 16.5, y: 2)]]
        static let ibeam = [
            [CGPoint(x: 1.4, y: 1.5), CGPoint(x: 5, y: 2.5), CGPoint(x: 8.6, y: 1.5)],
            [CGPoint(x: 5, y: 2.5), CGPoint(x: 5, y: 17.5)],
            [CGPoint(x: 1.4, y: 18.5), CGPoint(x: 5, y: 17.5), CGPoint(x: 8.6, y: 18.5)],
        ]
        static let exclamation = [
            [CGPoint(x: 3, y: 2), CGPoint(x: 3, y: 10.5)],
            [CGPoint(x: 3, y: 15.8 - dotLength), CGPoint(x: 3, y: 15.8 + dotLength)],
        ]
        /// Holds the widest shape, so strokes on their way are never cut off.
        static let canvas = CGSize(width: 116, height: 32)

        static func width(_ glyph: PillGlyph) -> CGFloat {
            switch glyph {
            case .wave: CGFloat(rest.count) * (barWidth + barGap) - barGap
            case .shortWave: CGFloat(shortWave.count) * (barWidth + barGap) - barGap
            case .lines: linesBox.width
            case .tick: tickBox.width
            case .ibeam: ibeamBox.width
            case .exclamation: exclamationBox.width
            }
        }
    }

    /// The pill's shadows, blurred once into pictures that stretch to its width.
    enum Shadow {
        static let cap = Motion.glowRoom + Size.pillHeight / 2
        private struct Cast { let y, blur, spread: CGFloat; let colour: NSColor }
        private static let contactCast = Cast(y: 2, blur: 8, spread: 0, colour: .black.withAlphaComponent(Opacity.contact))

        static func under(dark: Bool) -> NSImage { dark ? underDark : underLight }
        static func glow(dark: Bool) -> NSImage { dark ? glowDark : glowLight }

        private static func drop(dark: Bool) -> Cast {
            Cast(y: 12, blur: 32, spread: -8, colour: dark ? .black.withAlphaComponent(Opacity.shadowDark)
                : NSColor(srgbRed: 10 / 255, green: 20 / 255, blue: 50 / 255, alpha: Opacity.shadowLight))
        }
        private static func voice(dark: Bool) -> Cast {
            Cast(y: 6, blur: 34, spread: 0, colour: (dark ? Colour.voiceDark : Colour.voiceLight).withAlphaComponent(Opacity.glow))
        }
        private static let underLight = image([drop(dark: false), contactCast])
        private static let underDark = image([drop(dark: true), contactCast])
        private static let glowLight = image([drop(dark: false), voice(dark: false)])
        private static let glowDark = image([drop(dark: true), voice(dark: true)])

        /// The panel's, stretched both ways from `panelCap` in from each side.
        static func panel(dark: Bool) -> NSImage { dark ? panelDark : panelLight }
        static let panelRoom = Panel.bottom
        static let panelCap = panelRoom + Panel.radius + 44  // the blur has evened out by here
        private static let panelLight = panelImage(.init(srgbRed: 10 / 255, green: 20 / 255, blue: 50 / 255, alpha: Opacity.shadowLight))
        private static let panelDark = panelImage(.black.withAlphaComponent(Opacity.shadowDark))
        private static func panelImage(_ colour: NSColor) -> NSImage {
            image([Cast(y: 24, blur: 60, spread: -12, colour: colour),
                   Cast(y: 6, blur: 18, spread: 0, colour: NSColor(srgbRed: 10 / 255, green: 20 / 255, blue: 50 / 255, alpha: Opacity.contact))],
                  size: CGSize(width: 2 * panelCap + 1, height: 2 * panelCap + 1), room: panelRoom, radius: Panel.radius)
        }

        private static func image(_ casts: [Cast]) -> NSImage {
            image(casts, size: CGSize(width: 2 * cap + 1, height: Size.pillHeight + 2 * Motion.glowRoom),
                  room: Motion.glowRoom, radius: Size.pillHeight / 2)
        }

        private static func image(_ casts: [Cast], size: CGSize, room: CGFloat, radius: CGFloat) -> NSImage {
            NSImage(size: size, flipped: false) { bounds in
                let surface = bounds.insetBy(dx: room, dy: room)
                let outside = NSBezierPath(rect: bounds)
                outside.append(NSBezierPath(roundedRect: surface, xRadius: radius, yRadius: radius))
                outside.windingRule = .evenOdd
                for cast in casts {
                    NSGraphicsContext.saveGraphicsState()
                    outside.addClip()  // the glass is see-through, so nothing is painted under it
                    // The shape is drawn off the picture, and only its shadow lands in it.
                    let away = bounds.width * 2
                    let shadow = NSShadow()
                    shadow.shadowColor = cast.colour
                    shadow.shadowBlurRadius = cast.blur
                    shadow.shadowOffset = NSSize(width: -away, height: -cast.y)
                    shadow.set()
                    let shape = surface.insetBy(dx: -cast.spread, dy: -cast.spread).offsetBy(dx: away, dy: 0)
                    let corner = max(0, radius + cast.spread)
                    NSColor.black.setFill()
                    NSBezierPath(roundedRect: shape, xRadius: corner, yRadius: corner).fill()
                    NSGraphicsContext.restoreGraphicsState()
                }
                return true
            }
        }
    }
}

/// What Oro is doing. Each state has one colour, shown by the status dot in Settings; the pill says it with strokes. Rose means listening and nothing else.
enum Status {
    case listening, writing, downloading, attention, failed, done

    var nsColor: NSColor {
        switch self {
        case .listening: Brand.accent
        case .writing: .white
        case .downloading: .systemCyan
        case .attention: .systemOrange
        case .failed: .systemRed
        case .done: .systemGreen
        }
    }

    var color: Color { Color(nsColor: nsColor) }

    /// Pulsing says "still going".
    var pulses: Bool { self == .writing || self == .downloading }

    /// Light-mode outline for the dot on a window. Each is a darker shade of the
    /// dot's own colour that reaches 3:1 against the window, which the fill alone
    /// does not (white 1.2, cyan 1.8, green 1.9, orange 1.9, red 3.0).
    var lightRing: NSColor {
        switch self {
        case .listening: Brand.windowAccentLight
        case .writing: NSColor(srgbRed: 0x6E / 255, green: 0x6E / 255, blue: 0x73 / 255, alpha: 1)
        case .downloading: NSColor(srgbRed: 0x0E / 255, green: 0x6E / 255, blue: 0x96 / 255, alpha: 1)
        case .attention: NSColor(srgbRed: 0xA8 / 255, green: 0x52 / 255, blue: 0x00 / 255, alpha: 1)
        case .failed: NSColor(srgbRed: 0xC0 / 255, green: 0x26 / 255, blue: 0x1E / 255, alpha: 1)
        case .done: NSColor(srgbRed: 0x1F / 255, green: 0x7A / 255, blue: 0x34 / 255, alpha: 1)
        }
    }
}

struct StatusDot: View {
    let status: Status
    // A new identity per state gives each state a fresh pulse, so a dot that
    // stops pulsing (loading, then ready) comes back to full strength.
    var body: some View { Dot(status: status).id(status) }

    private struct Dot: View {
        let status: Status
        @Environment(\.colorScheme) private var scheme
        @State private var dim = false
        @Environment(\.accessibilityReduceMotion) private var reduceMotion

        var body: some View {
            Circle().fill(status.color)
                .overlay(ring)
                .frame(width: Design.Size.dot, height: Design.Size.dot)
                .opacity(dim ? Design.Opacity.pulseLow : 1)
                .onAppear { if status.pulses && !reduceMotion { withAnimation(Design.Motion.pulse) { dim = true } } }
        }

        @ViewBuilder private var ring: some View {
            if scheme == .dark {
                Circle().strokeBorder(.separator, lineWidth: 0.5)
            } else {
                Circle().strokeBorder(Color(nsColor: status.lightRing), lineWidth: 1)
            }
        }
    }
}
