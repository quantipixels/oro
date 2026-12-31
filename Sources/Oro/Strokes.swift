import Foundation

/// The shape the pill's strokes make.
enum PillGlyph: CaseIterable {
    case wave, shortWave, lines, tick, ibeam, exclamation
}

/// One stroke of the pill: a line from `a` through `m` to `b`, measured from the middle of the glyph.
/// Every glyph has the same number of strokes, so each has a partner to move to.
struct Stroke: Equatable {
    var a, m, b: CGPoint
    var width: CGFloat
    var opacity: Double
    /// How much of each ink: voice, text, accent, warn.
    var ink: SIMD4<Double>

    static let count = Design.Glyph.rest.count

    /// The strokes of `glyph`, with `levels` (0 to 1, one for each bar) for the waves. A glyph drawn
    /// with fewer strokes has the others lying unseen on them.
    static func strokes(_ glyph: PillGlyph, levels: [CGFloat]) -> [Stroke] {
        let shape = drawn(glyph, levels: levels)
        return (0..<count).map { i in
            let j = i * shape.count / count
            var stroke = shape[j]
            if i > 0 && (i - 1) * shape.count / count == j { stroke.opacity = 0 }
            return stroke
        }
    }

    private static func drawn(_ glyph: PillGlyph, levels: [CGFloat]) -> [Stroke] {
        typealias G = Design.Glyph
        switch glyph {
        case .wave, .shortWave:
            let bars = glyph == .wave ? 0..<count : G.shortWave
            return bars.enumerated().map { place, i in
                let level = i < levels.count ? levels[i] : 0
                let height = min(G.waveHeight, max(G.barWidth, G.rest[i] * (G.quiet + level)))
                let x = (CGFloat(place) - CGFloat(bars.count - 1) / 2) * (G.barWidth + G.barGap)
                let half = (height - G.barWidth) / 2 + G.dotLength
                return Stroke(a: CGPoint(x: x, y: -half), m: CGPoint(x: x, y: 0), b: CGPoint(x: x, y: half),
                              width: G.barWidth, opacity: i < G.fadedEnds || i >= count - G.fadedEnds ? Design.Opacity.waveEnd : 1,
                              ink: SIMD4(1, 0, 0, 0))
            }
        case .lines, .tick, .ibeam, .exclamation:
            let (box, width, ink, paths): (CGSize, CGFloat, SIMD4<Double>, [[CGPoint]]) = switch glyph {
            case .tick: (G.tickBox, G.line, SIMD4(0, 1, 0, 0), G.tick)
            case .ibeam: (G.ibeamBox, G.ibeamLine, SIMD4(0, 0, 1, 0), G.ibeam)
            case .exclamation: (G.exclamationBox, G.exclamationLine, SIMD4(0, 0, 0, 1), G.exclamation)
            default: (G.linesBox, G.line, SIMD4(0, 1, 0, 0), G.lines)
            }
            return paths.map { points in
                let moved = points.map { CGPoint(x: $0.x - box.width / 2, y: $0.y - box.height / 2) }
                let first = moved[0], last = moved[moved.count - 1]
                let middle = moved.count == 3 ? moved[1] : CGPoint(x: (first.x + last.x) / 2, y: (first.y + last.y) / 2)
                return Stroke(a: first, m: middle, b: last, width: width, opacity: 1, ink: ink)
            }
        }
    }

    /// `from` on its way to `to`: 0 is all `from`, 1 all `to`. It eases in and out and never goes past.
    static func between(_ from: [Stroke], _ to: [Stroke], _ progress: Double) -> [Stroke] {
        // The ends are given back as they are: the sums below can miss them by a rounding.
        if progress <= 0 { return from }
        if progress >= 1 { return to }
        let eased = progress * progress * (3 - 2 * progress)
        func mix(_ a: CGPoint, _ b: CGPoint) -> CGPoint {
            CGPoint(x: a.x + (b.x - a.x) * eased, y: a.y + (b.y - a.y) * eased)
        }
        return zip(from, to).map { old, new in
            Stroke(a: mix(old.a, new.a), m: mix(old.m, new.m), b: mix(old.b, new.b),
                   width: old.width + (new.width - old.width) * eased,
                   opacity: old.opacity + (new.opacity - old.opacity) * eased,
                   ink: old.ink + (new.ink - old.ink) * eased)
        }
    }

    /// How lit writing line `line` is `time` seconds in: each brightens in turn, like writing.
    static func lit(line: Int, at time: TimeInterval) -> Double {
        let cycle = Design.Motion.writing
        var x = (time - Double(line) * Design.Motion.writingStep).truncatingRemainder(dividingBy: cycle) / cycle
        if x < 0 { x += 1 }
        return Design.Opacity.lineLow + (1 - Design.Opacity.lineLow) * max(0, 1 - abs(x - 0.25) / 0.25)
    }
}

/// When the pill's drawing may stand still.
enum PillMotion {
    /// The strokes are redrawn only while something moves them and someone could see it.
    static func paused(shown: Bool, reduceMotion: Bool, moving: Bool, glyph: PillGlyph) -> Bool {
        !shown || reduceMotion || !(moving || glyph == .lines)
    }

    /// The share of the click request's time still left, for its rim.
    static func remaining(until end: Date, at now: Date, of window: TimeInterval) -> CGFloat {
        CGFloat(min(1, max(0, end.timeIntervalSince(now) / window)))
    }
}
