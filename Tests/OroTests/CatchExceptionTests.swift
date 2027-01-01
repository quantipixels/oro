import AVFoundation
import AppKit
import OroObjC
import XCTest
@testable import Oro

final class CatchExceptionTests: XCTestCase {
    func testRaisedExceptionBecomesAnErrorWithNameAndReason() {
        let error = OroCatchException {
            NSException(name: NSExceptionName("OroTestException"), reason: "tap went wrong", userInfo: nil).raise()
        }
        XCTAssertNotNil(error)
        let info = (error as NSError?)?.userInfo
        XCTAssertEqual(info?["name"] as? String, "OroTestException")
        XCTAssertEqual(info?["reason"] as? String, "tap went wrong")
        XCTAssertTrue(error?.localizedDescription.contains("OroTestException") == true)
        XCTAssertTrue(error?.localizedDescription.contains("tap went wrong") == true)
    }

    func testQuietBlockReturnsNil() {
        var ran = false
        XCTAssertNil(OroCatchException { ran = true })
        XCTAssertTrue(ran)
    }

    func testSecondTapOnTheSameBusIsCaughtNotFatal() throws {
        let engine = AVAudioEngine()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        try XCTSkipUnless(
            format.channelCount > 0 && format.sampleRate > 0,
            "No usable input device on this Mac, so a real tap cannot be installed.")
        defer { input.removeTap(onBus: 0) }
        XCTAssertNil(OroCatchException { input.installTap(onBus: 0, bufferSize: 2048, format: format) { _, _ in } })
        let error = OroCatchException { input.installTap(onBus: 0, bufferSize: 2048, format: format) { _, _ in } }
        XCTAssertNotNil(error, "a second tap on bus 0 should raise and be caught")
        print("caught real exception: \(error?.localizedDescription ?? "none")")
    }
}

final class MenuBarIconTests: XCTestCase {
    func testListeningImageIsDrawnAndIdleStaysATemplate() {
        let listening = menuBarImage(symbol: Brand.barsSymbol, listening: true)
        let idle = menuBarImage(symbol: Brand.barsSymbol, listening: false)
        XCTAssertFalse(listening.isTemplate)
        XCTAssertTrue(idle.isTemplate)
        XCTAssertEqual(idle.size, NSSize(width: 19, height: 16))
        XCTAssertEqual(idle.accessibilityDescription, Brand.name)
        XCTAssertGreaterThan(opaquePixels(listening), 0)
        XCTAssertGreaterThan(opaquePixels(idle), 0)
    }

    func testMissingSymbolFallsBackInsteadOfNil() {
        let image = menuBarImage(symbol: "not.a.real.symbol", listening: true)
        XCTAssertFalse(image.isTemplate)
        XCTAssertGreaterThan(opaquePixels(image), 0)
    }

    func testMenuBarImagesArePreCachedForNineSteps() {
        XCTAssertEqual(Config.Recording.menuMeterInterval, 0.04)
        XCTAssertEqual(Config.Recording.menuWaveMaxStep, 8)
        XCTAssertEqual(Brand.listeningBarImages.count, 9)
        XCTAssertEqual(Brand.readyBarImages.count, 9)
        XCTAssertTrue(Brand.readyBarImage === Brand.readyBarImages[8])
        XCTAssertTrue(Brand.readyBarImage.isTemplate)
        XCTAssertEqual(Brand.readyBarImage.size, NSSize(width: 19, height: 16))
        XCTAssertTrue(Brand.barsImage(listening: false) === Brand.readyBarImage)
        for step in 0...8 {
            let listening = Brand.listeningBarImages[step]
            XCTAssertFalse(listening.isTemplate)
            XCTAssertEqual(listening.size, NSSize(width: 19, height: 16))
            XCTAssertEqual(listening.accessibilityDescription, Brand.name)
            XCTAssertTrue(Brand.barsImage(listening: true, step: step) === listening)
            XCTAssertTrue(menuBarImage(symbol: Brand.barsSymbol, listening: true, step: step) === listening)

            let ready = Brand.readyBarImages[step]
            XCTAssertTrue(ready.isTemplate)
            XCTAssertEqual(ready.size, NSSize(width: 19, height: 16))
            XCTAssertEqual(ready.accessibilityDescription, Brand.name)
            XCTAssertTrue(Brand.barsImage(listening: false, step: step) === ready)
            XCTAssertTrue(menuBarImage(symbol: Brand.barsSymbol, listening: false, step: step) === ready)
        }
        XCTAssertTrue(Brand.barsImage(listening: true, step: -5) === Brand.listeningBarImages[0])
        XCTAssertTrue(Brand.barsImage(listening: true, step: 99) === Brand.listeningBarImages[8])
        XCTAssertTrue(Brand.barsImage(listening: false, step: -5) === Brand.readyBarImages[0])
        XCTAssertTrue(Brand.barsImage(listening: false, step: 99) === Brand.readyBarImages[8])
        XCTAssertNotEqual(pixelBytes(Brand.listeningBarImages[0]), pixelBytes(Brand.listeningBarImages[8]))
        XCTAssertNotEqual(pixelBytes(Brand.readyBarImages[0]), pixelBytes(Brand.readyBarImages[8]))
    }

    func testMenuBarWaveReturnsToRestOneStepAtATime() {
        var wave = MenuBarWave()
        wave.setLevel(0)
        for _ in 0..<6 { _ = wave.tick(reduceMotion: false) }
        XCTAssertEqual(wave.step, 2)

        // Ending listening switches target to 8 without jumping the current step.
        wave.returnToRest(reduceMotion: false)
        XCTAssertEqual(wave.step, 2)
        XCTAssertEqual(wave.target, 8)
        for expected in 3...8 {
            XCTAssertEqual(wave.tick(reduceMotion: false), expected)
        }
        XCTAssertEqual(wave.tick(reduceMotion: false), 8)

        // Reduce Motion jumps straight to rest.
        wave.setLevel(0)
        _ = wave.tick(reduceMotion: false)
        wave.returnToRest(reduceMotion: true)
        XCTAssertEqual(wave.step, 8)
        XCTAssertEqual(wave.target, 8)
    }

    func testMenuBarWaveResumesListeningMidRise() {
        var wave = MenuBarWave()
        wave.setLevel(0)
        for _ in 0..<6 { _ = wave.tick(reduceMotion: false) }
        XCTAssertEqual(wave.step, 2)

        // Returning to rest climbs 2 -> 3 -> 4.
        wave.returnToRest(reduceMotion: false)
        XCTAssertEqual(wave.tick(reduceMotion: false), 3)
        XCTAssertEqual(wave.tick(reduceMotion: false), 4)

        // Listening resumes mid-rise: keeps step 4 instead of resetting to 0 or 8.
        wave.returnToRest(reduceMotion: false)
        XCTAssertEqual(wave.step, 4)
        XCTAssertEqual(wave.target, 8)
        XCTAssertEqual(wave.tick(reduceMotion: false), 5)

        // Incoming quiet level steers back down from the current step.
        wave.setLevel(0.25) // target 2
        XCTAssertEqual(wave.tick(reduceMotion: false), 4)
        XCTAssertEqual(wave.tick(reduceMotion: false), 3)
        XCTAssertEqual(wave.tick(reduceMotion: false), 2)
    }

    func testMenuBarWaveQuantizesAndStepsOneFrameAtATime() {
        XCTAssertEqual(MenuBarWave.targetStep(for: 0), 0)
        XCTAssertEqual(MenuBarWave.targetStep(for: 0.5), 4)
        XCTAssertEqual(MenuBarWave.targetStep(for: 1), 8)
        XCTAssertEqual(MenuBarWave.targetStep(for: -0.2), 0)
        XCTAssertEqual(MenuBarWave.targetStep(for: 1.5), 8)
        XCTAssertEqual(MenuBarWave.targetStep(for: .nan), 0)
        XCTAssertEqual(MenuBarWave.targetStep(for: 0.0625), 1)

        var wave = MenuBarWave()
        XCTAssertEqual(wave.step, 8)

        wave.setLevel(0)
        for expected in stride(from: 7, through: 0, by: -1) {
            XCTAssertEqual(wave.tick(reduceMotion: false), expected)
        }
        XCTAssertEqual(wave.tick(reduceMotion: false), 0)

        wave.setLevel(0.75) // target 6
        for expected in 1...6 {
            XCTAssertEqual(wave.tick(reduceMotion: false), expected)
        }
        XCTAssertEqual(wave.tick(reduceMotion: false), 6)

        // Reset restores full rest height.
        wave.reset()
        XCTAssertEqual(wave.step, 8)
        XCTAssertEqual(wave.target, 8)
    }

    func testMenuBarWaveStaysAtStepEightWithReduceMotion() {
        var wave = MenuBarWave()
        wave.setLevel(0)
        XCTAssertEqual(wave.tick(reduceMotion: true), 8)
        XCTAssertEqual(wave.tick(reduceMotion: true), 8)
    }

    func testWriteIconUsesExpectedTileAndMarkColours() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("oro-icon-\(UUID()).png")
        defer { try? FileManager.default.removeItem(at: url) }
        try Brand.writeIcon(to: url)
        let data = try Data(contentsOf: url)
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        XCTAssertEqual(rep.pixelsWide, 1024)
        XCTAssertEqual(rep.pixelsHigh, 1024)
        XCTAssertEqual(rep.colorSpace.cgColorSpace?.name, CGColorSpace.sRGB)
        let bytes = try XCTUnwrap(rep.bitmapData)
        let bpp = rep.bitsPerPixel / 8

        func rgb(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let i = y * rep.bytesPerRow + x * bpp
            return (Int(bytes[i]), Int(bytes[i + 1]), Int(bytes[i + 2]))
        }
        func near(_ a: (Int, Int, Int), _ b: (Int, Int, Int), tolerance: Int = 1) -> Bool {
            abs(a.0 - b.0) <= tolerance && abs(a.1 - b.1) <= tolerance && abs(a.2 - b.2) <= tolerance
        }
        // Top inner tile (near #753064), bottom tile (solid #43163B), cursor bar center (#FFD3E1).
        XCTAssertTrue(near(rgb(512, 118), (0x75, 0x30, 0x64), tolerance: 3), "top tile got \(rgb(512, 118))")
        XCTAssertTrue(near(rgb(512, 850), (0x43, 0x16, 0x3B)), "bottom tile got \(rgb(512, 850))")
        XCTAssertTrue(near(rgb(764, 512), (0xFF, 0xD3, 0xE1)), "cursor mark got \(rgb(764, 512))")
    }

    private func pixelBytes(_ image: NSImage) -> [UInt8] {
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 38, pixelsHigh: 32, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: 19, height: 16)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 0, y: 0, width: 19, height: 16))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return [] }
        return Array(UnsafeBufferPointer(start: data, count: rep.bytesPerRow * rep.pixelsHigh))
    }

    private func opaquePixels(_ image: NSImage) -> Int {
        let side = 36
        let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = NSSize(width: side, height: side)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(x: 4, y: 4, width: 28, height: 28))
        NSGraphicsContext.restoreGraphicsState()
        guard let data = rep.bitmapData else { return 0 }
        var opaque = 0
        for i in 0..<(side * side) where data[i * 4 + 3] > 16 { opaque += 1 }
        return opaque
    }
}
