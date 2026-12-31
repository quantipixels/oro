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
