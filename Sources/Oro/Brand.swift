import AppKit

/// Everything that makes Oro look and sound like Oro. Change it here.
/// The app icon is drawn from these values at build time, unless
/// Brand/AppIcon.png exists (1024×1024), which is used instead.
enum Brand {
    static let name = "Oro"

    /// Oro's colour. It means "listening" and nothing else.
    static let accent = NSColor(srgbRed: 0.94, green: 0.42, blue: 0.61, alpha: 1)       // rose #F06C9B

    // The app icon: a gradient down the tile, a rim of light and five bars.
    static let iconTop = NSColor(srgbRed: 0xF5 / 255, green: 0x8B / 255, blue: 0xB1 / 255, alpha: 1)      // #F58BB1
    static let iconMiddle = NSColor(srgbRed: 0xD0 / 255, green: 0x50 / 255, blue: 0x7F / 255, alpha: 1)   // #D0507F
    static let iconBottom = NSColor(srgbRed: 0x5A / 255, green: 0x1E / 255, blue: 0x4A / 255, alpha: 1)   // plum #5A1E4A

    /// The menu-bar icon's name while Oro is idle or listening: its own five bars, not a symbol.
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

    /// The five bars for the menu bar, in a 19×16 box: each one's left, top and height.
    private static let menuBars: [(x: CGFloat, y: CGFloat, height: CGFloat)] =
        [(1, 6, 4), (4.7, 3.5, 9), (8.4, 1, 14), (12.1, 4.25, 7.5), (15.8, 6, 4)]

    /// The bars as a template image, or rose while listening.
    static func barsImage(listening: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 19, height: 16), flipped: true) { _ in
            (listening ? Brand.accent : .black).setFill()
            for bar in menuBars {
                NSBezierPath(roundedRect: NSRect(x: bar.x, y: bar.y, width: 2, height: bar.height), xRadius: 1, yRadius: 1).fill()
            }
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

        func shade(_ outline: [CGPath], _ stops: [(colour: NSColor, at: CGFloat)]) {
            context.saveGState()
            outline.forEach(context.addPath)
            context.clip(using: .evenOdd)
            let gradient = CGGradient(colorsSpace: srgb, colors: stops.map(\.colour.cgColor) as CFArray,
                                      locations: stops.map(\.at))!
            context.drawLinearGradient(gradient, start: CGPoint(x: 50, y: tile.minY), end: CGPoint(x: 50, y: tile.maxY), options: [])
            context.restoreGState()
        }
        shade([shape], [(iconTop, 0), (iconMiddle, 0.45), (iconBottom, 1)])
        let inner = CGPath(roundedRect: tile.insetBy(dx: 1.4, dy: 1.4), cornerWidth: 21.6, cornerHeight: 21.6, transform: nil)
        shade([shape, inner], [(.white.withAlphaComponent(0.75), 0), (.white.withAlphaComponent(0.08), 0.4),
                               (.white.withAlphaComponent(0.3), 1)])

        context.setStrokeColor(NSColor.white.cgColor)
        context.setLineWidth(6.5)
        context.setLineCap(.round)
        for (x, top, bottom) in [(22, 45, 55), (36, 33, 67), (50, 23, 77), (64, 36, 64), (78, 45, 55)] {
            context.move(to: CGPoint(x: x, y: top))
            context.addLine(to: CGPoint(x: x, y: bottom))
        }
        context.strokePath()

        let rep = NSBitmapImageRep(cgImage: context.makeImage()!)
        try rep.representation(using: .png, properties: [:])!.write(to: url)
    }
}
