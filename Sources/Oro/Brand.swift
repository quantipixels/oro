import AppKit

/// Everything that makes Oro look and sound like Oro. Change it here.
/// The app icon is drawn from these values at build time, unless
/// Brand/AppIcon.png exists (1024×1024), which is used instead.
enum Brand {
    static let name = "Ọ̀rọ̀"

    /// Oro's colour. It means "listening" and nothing else.
    static let accent = NSColor(srgbRed: 0.94, green: 0.42, blue: 0.61, alpha: 1)       // rose #F06C9B

    // The app icon: a gradient down the tile, a rim of light, and the wave-and-cursor mark.
    static let iconTop = NSColor(srgbRed: 0x75 / 255, green: 0x30 / 255, blue: 0x64 / 255, alpha: 1)      // #753064
    static let iconBottom = NSColor(srgbRed: 0x43 / 255, green: 0x16 / 255, blue: 0x3B / 255, alpha: 1)   // plum #43163B
    static let iconMark = NSColor(srgbRed: 0xFF / 255, green: 0xD3 / 255, blue: 0xE1 / 255, alpha: 1)     // #FFD3E1

    /// The menu-bar icon's name while Oro is idle or listening: its own wave and cursor, not a symbol.
    static let barsSymbol = "oro.bars"
    // Menu-bar icon for the other states (SF Symbols names).
    static let busySymbol = "ellipsis.circle"
    static let downloadSymbol = "arrow.down.circle"
    static let errorSymbol = "exclamationmark.triangle"

    // System sounds played when listening starts and stops (preloaded to avoid disk I/O per take).
    static let startSound = "Tink"
    static let stopSound = "Pop"
    private static let startSoundEffect: NSSound? = NSSound(named: startSound)
    private static let stopSoundEffect: NSSound? = NSSound(named: stopSound)

    static func playStartSound() { play(startSoundEffect) }
    static func playStopSound() { play(stopSoundEffect) }

    private static func play(_ sound: NSSound?) {
        guard let sound else { return }
        if sound.isPlaying { sound.stop() }
        sound.play()
    }

    /// Pre-cached menu-bar images for listening and ready states (steps 0...menuWaveMaxStep).
    static let listeningBarImages: [NSImage] = (0...Config.Recording.menuWaveMaxStep).map { step in
        makeMenuBarImage(listening: true, step: step)
    }
    static let readyBarImages: [NSImage] = (0...Config.Recording.menuWaveMaxStep).map { step in
        makeMenuBarImage(listening: false, step: step)
    }
    static let readyBarImage: NSImage = readyBarImages[Config.Recording.menuWaveMaxStep]

    /// The wave-and-cursor mark as a template image when ready, or rose while listening, at `step` (0...8).
    static func barsImage(listening: Bool, step: Int = Config.Recording.menuWaveMaxStep) -> NSImage {
        let clamped = min(Config.Recording.menuWaveMaxStep, max(0, step))
        return listening ? listeningBarImages[clamped] : readyBarImages[clamped]
    }

    private static func makeMenuBarImage(listening: Bool, step: Int) -> NSImage {
        let maxStep = Config.Recording.menuWaveMaxStep
        let clamped = min(maxStep, max(0, step))
        let scale = CGFloat(clamped) / CGFloat(maxStep)
        func waveY(_ y: CGFloat) -> CGFloat { 8 + (y - 8) * scale }

        let image = NSImage(size: NSSize(width: 19, height: 16), flipped: true) { _ in
            (listening ? Brand.accent : .black).setStroke()

            let wave = NSBezierPath()
            wave.lineWidth = 2.2
            wave.lineCapStyle = .round
            wave.lineJoinStyle = .round
            wave.move(to: NSPoint(x: 2.233, y: waveY(8)))
            wave.line(to: NSPoint(x: 2.566, y: waveY(6.251)))
            wave.curve(to: NSPoint(x: 4.492, y: waveY(4.736)),
                       controlPoint1: NSPoint(x: 2.74, y: waveY(5.336)),
                       controlPoint2: NSPoint(x: 3.562, y: waveY(4.69)))
            wave.curve(to: NSPoint(x: 6.259, y: waveY(6.433)),
                       controlPoint1: NSPoint(x: 5.422, y: waveY(4.781)),
                       controlPoint2: NSPoint(x: 6.176, y: waveY(5.505)))
            wave.line(to: NSPoint(x: 6.54, y: waveY(9.558)))
            wave.curve(to: NSPoint(x: 8.078, y: waveY(11.153)),
                       controlPoint1: NSPoint(x: 6.615, y: waveY(10.385)),
                       controlPoint2: NSPoint(x: 7.255, y: waveY(11.048)))
            wave.curve(to: NSPoint(x: 9.965, y: waveY(9.992)),
                       controlPoint1: NSPoint(x: 8.902, y: waveY(11.257)),
                       controlPoint2: NSPoint(x: 9.687, y: waveY(10.774)))
            wave.line(to: NSPoint(x: 10.373, y: waveY(8.842)))
            wave.curve(to: NSPoint(x: 11.567, y: waveY(8)),
                       controlPoint1: NSPoint(x: 10.553, y: waveY(8.337)),
                       controlPoint2: NSPoint(x: 11.031, y: waveY(8)))
            wave.line(to: NSPoint(x: 12, y: waveY(8)))
            wave.stroke()

            let cursor = NSBezierPath()
            cursor.lineWidth = 2.2
            cursor.lineCapStyle = .round
            cursor.lineJoinStyle = .round
            cursor.move(to: NSPoint(x: 15.83, y: 3.5))
            cursor.line(to: NSPoint(x: 15.83, y: 12.5))
            cursor.stroke()

            return true
        }
        image.isTemplate = !listening
        image.accessibilityDescription = name
        return image
    }

    /// Draws the app icon as a 1024×1024 sRGB PNG: the design's 100-unit box, its 92 tile
    /// scaled onto the 824 tile of Apple's icon grid.
    static func writeIcon(to url: URL) throws {
        let srgb = CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: 1024, height: 1024, bitsPerComponent: 8, bytesPerRow: 0, space: srgb,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        let scale: CGFloat = 824 / 92
        context.translateBy(x: 100 - 4 * scale, y: 924 + 4 * scale)
        context.scaleBy(x: scale, y: -scale)  // the design's own measures, y down
        let tile = CGRect(x: 4, y: 4, width: 92, height: 92)
        let shape = CGPath(roundedRect: tile, cornerWidth: 23, cornerHeight: 23, transform: nil)

        context.saveGState()
        // A shadow is measured in pixels, whatever the scale.
        context.setShadow(offset: CGSize(width: 0, height: -10), blur: 24,
                          color: NSColor.black.withAlphaComponent(Design.Opacity.iconShadow).cgColor)
        context.addPath(shape)
        context.setFillColor(iconBottom.cgColor)
        context.fillPath()
        context.restoreGState()

        func shade(_ outline: [CGPath], _ stops: [(colour: NSColor, at: CGFloat)],
                   from start: CGPoint = CGPoint(x: 50, y: tile.minY),
                   to end: CGPoint = CGPoint(x: 50, y: tile.maxY),
                   options: CGGradientDrawingOptions = []) {
            context.saveGState()
            outline.forEach(context.addPath)
            context.clip(using: .evenOdd)
            let gradient = CGGradient(colorsSpace: srgb, colors: stops.map(\.colour.cgColor) as CFArray,
                                      locations: stops.map(\.at))!
            context.drawLinearGradient(gradient, start: start, end: end, options: options)
            context.restoreGState()
        }
        shade([shape], [(iconTop, 0), (iconBottom, 0.7), (iconBottom, 1)])
        let inner = CGPath(roundedRect: tile.insetBy(dx: 1.2, dy: 1.2), cornerWidth: 21.8, cornerHeight: 21.8, transform: nil)
        shade([shape, inner], [(.white.withAlphaComponent(0.5), 0), (.white.withAlphaComponent(0.06), 0.4),
                               (.white.withAlphaComponent(0.22), 1)],
              from: CGPoint(x: 4.7, y: 4.7), to: CGPoint(x: 50, y: 95.3),
              options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])

        context.saveGState()
        context.translateBy(x: 50, y: 50)
        context.scaleBy(x: 1.38, y: 1.38)
        context.translateBy(x: -22.6, y: -24)
        context.setStrokeColor(iconMark.cgColor)
        context.setLineWidth(6.6)
        context.setLineCap(.round)
        context.setLineJoin(.round)

        let wave = CGMutablePath()
        wave.move(to: CGPoint(x: 2.2, y: 24))
        wave.addLine(to: CGPoint(x: 3.199, y: 18.753))
        wave.addCurve(to: CGPoint(x: 8.975, y: 14.207),
                      control1: CGPoint(x: 3.721, y: 16.009),
                      control2: CGPoint(x: 6.185, y: 14.069))
        wave.addCurve(to: CGPoint(x: 14.277, y: 19.298),
                      control1: CGPoint(x: 11.765, y: 14.344),
                      control2: CGPoint(x: 14.027, y: 16.516))
        wave.addLine(to: CGPoint(x: 15.121, y: 28.675))
        wave.addCurve(to: CGPoint(x: 19.735, y: 33.458),
                      control1: CGPoint(x: 15.345, y: 31.155),
                      control2: CGPoint(x: 17.264, y: 33.145))
        wave.addCurve(to: CGPoint(x: 25.394, y: 29.975),
                      control1: CGPoint(x: 22.205, y: 33.771),
                      control2: CGPoint(x: 24.56, y: 32.321))
        wave.addLine(to: CGPoint(x: 26.619, y: 26.527))
        wave.addCurve(to: CGPoint(x: 30.2, y: 24),
                      control1: CGPoint(x: 27.158, y: 25.012),
                      control2: CGPoint(x: 28.592, y: 24))
        wave.addLine(to: CGPoint(x: 31.5, y: 24))
        context.addPath(wave)

        context.move(to: CGPoint(x: 43, y: 10.5))
        context.addLine(to: CGPoint(x: 43, y: 37.5))
        context.strokePath()
        context.restoreGState()

        let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}

/// Tracks the menu-bar wave's 9-step animation (0 = flat line, maxStep = full wave).
struct MenuBarWave {
    let maxStep: Int
    private(set) var step: Int
    private(set) var target: Int

    init(maxStep: Int = Config.Recording.menuWaveMaxStep) {
        self.maxStep = maxStep
        self.step = maxStep
        self.target = maxStep
    }

    static func targetStep(for level: CGFloat, maxStep: Int = Config.Recording.menuWaveMaxStep) -> Int {
        guard level.isFinite else { return 0 }
        return min(maxStep, max(0, Int((level * CGFloat(maxStep)).rounded())))
    }

    mutating func setLevel(_ level: CGFloat) {
        target = Self.targetStep(for: level, maxStep: maxStep)
    }

    /// Moves at most one step toward `target`. With Reduce Motion, stays at `maxStep`.
    @discardableResult
    mutating func tick(reduceMotion: Bool) -> Int {
        if reduceMotion {
            step = maxStep
            return step
        }
        if step < target {
            step += 1
        } else if step > target {
            step -= 1
        }
        return step
    }

    /// Targets full rest height without jumping `step`, so the wave rises back smoothly.
    mutating func returnToRest(reduceMotion: Bool = false) {
        target = maxStep
        if reduceMotion {
            step = maxStep
        }
    }

    mutating func reset() {
        step = maxStep
        target = maxStep
    }
}
