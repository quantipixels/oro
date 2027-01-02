import XCTest
@testable import Oro

final class BenchTests: XCTestCase {
    func testExactMatchHasNoWordErrors() {
        XCTAssertEqual(Bench.wordErrors(expected: "open the file", heard: "open the file"), 0)
    }

    func testSubstitutionInsertionAndDeletionEachCountOnce() {
        XCTAssertEqual(Bench.wordErrors(expected: "open the file", heard: "open the pile"), 1)
        XCTAssertEqual(Bench.wordErrors(expected: "open the file", heard: "open up the file"), 1)
        XCTAssertEqual(Bench.wordErrors(expected: "open the file", heard: "open file"), 1)
        XCTAssertEqual(Bench.wordErrors(expected: "open the file", heard: ""), 3)
        XCTAssertEqual(Bench.wordErrors(expected: "", heard: "hello there"), 2)
    }

    func testPunctuationAndCaseAreIgnored() {
        XCTAssertEqual(Bench.wordErrors(expected: "Well, don't stop.", heard: "well dont STOP"), 0)
        XCTAssertEqual(Bench.words("Don’t — stop!"), ["dont", "stop"])
    }

    func testComposedAndDecomposedYorubaMatchButToneMarksCount() {
        let composed = "Ẹ kọ́ ọ̀rọ̀".precomposedStringWithCanonicalMapping
        let decomposed = composed.decomposedStringWithCanonicalMapping
        XCTAssertNotEqual(Array(composed.unicodeScalars), Array(decomposed.unicodeScalars))
        XCTAssertEqual(Bench.wordErrors(expected: composed, heard: decomposed), 0)
        XCTAssertEqual(Bench.words(decomposed).count, 3)
        XCTAssertEqual(Bench.wordErrors(expected: "ọ̀rọ̀", heard: "oro"), 1)
    }

    func testMedianAndNearestRankP95() {
        XCTAssertEqual(Bench.median([3, 1, 2]), 2)
        XCTAssertEqual(Bench.median([4, 1, 3, 2]), 2.5)
        XCTAssertEqual(Bench.p95((1...100).map(Double.init)), 95)
        XCTAssertEqual(Bench.p95([7]), 7)
    }

    /// A defaults suite of the tests' own, emptied before and after. One name, as macOS keeps the empty file.
    private func suite() -> (UserDefaults, String) {
        let name = "oro-test-bench"
        UserDefaults.standard.removePersistentDomain(forName: name)
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return (defaults, name)
    }

    /// Not taking these as the command line opens the app, which saves its settings.
    func testSettingsCanFollowTheCommandLinePath() {
        for option in ["--transcribe", "--bench", "--bench-stream"] {
            XCTAssertEqual(HeadlessOro.path(after: option, in: ["Oro", option, "a"]), "a")
            XCTAssertEqual(HeadlessOro.path(after: option, in: ["Oro", option, "a", "-model", "v2"]), "a")
            XCTAssertNil(HeadlessOro.path(after: option, in: ["Oro", option]))
            XCTAssertNil(HeadlessOro.path(after: option, in: ["Oro", "-model", "v2"]))
        }
    }

    func testTheCommandLineSetUpSavesNoSetting() {
        let (defaults, name) = suite()
        _ = HeadlessOro(defaults: defaults)
        XCTAssertNil(defaults.persistentDomain(forName: name)?[Config.Key.hotkey])
        // As `-model v2` reads: a choice already there before the first launch.
        defaults.set("v2", forKey: Config.Key.model)
        _ = HeadlessOro(defaults: defaults)
        XCTAssertEqual(defaults.persistentDomain(forName: name)?.keys.sorted(), [Config.Key.model])
    }

    func testTheReportNamesTheLanguageCodes() throws {
        let (defaults, _) = suite()
        defaults.set(["fr", "de"], forKey: Config.Key.languages)
        let settings = Settings(defaults: defaults, saving: false)
        let json = try Bench.json(Bench.report([], totals: [], settings: settings))
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any])
        XCTAssertEqual(object["languages"] as? [String], ["fr", "de"])
    }

    func testClipsPairWithTextInFilenameOrder() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oro-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for (name, contents) in [("02.M4A", ""), ("02.txt", "two\n"), ("01.wav", ""), ("01.txt", "one"),
                                 ("03.caf", ""), ("notes.txt", "no audio"), ("04.mp3", ""), ("04.txt", "four")] {
            try contents.write(to: folder.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }

        let found = try Bench.clips(in: folder)
        XCTAssertEqual(found.clips.map(\.audio.lastPathComponent), ["01.wav", "02.M4A"])
        XCTAssertEqual(found.clips.map(\.expected), ["one", "two"])
        XCTAssertEqual(found.skipped, ["03.caf: no .txt beside it"])
    }

    func testTextThatIsNotUTF8IsNotCalledMissing() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oro-bench-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data().write(to: folder.appendingPathComponent("01.wav"))
        try Data([0x63, 0x61, 0x66, 0xE9]).write(to: folder.appendingPathComponent("01.txt"))  // Latin-1 "café"

        XCTAssertEqual(try Bench.clips(in: folder).skipped, ["01.wav: its .txt can't be read (save it as UTF-8)"])
    }
}
