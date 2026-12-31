import XCTest
@testable import Oro
import OroCore

final class WordsTests: XCTestCase {
    private let words = Words("um ->\nuh ->\nthank you ->\ne clair -> Éclair")

    func testFixesKeepWholeWordsAndLongestMatch() {
        XCTAssertEqual(words.apply("Use e clair today"), "Use Éclair today")
        XCTAssertEqual(words.apply("umbrella"), "umbrella")
        XCTAssertEqual(Words("off -> auth\nturn off -> turn off").apply("turn off, off"), "turn off, auth")
    }

    func testDeletionInTheMiddleKeepsOneSpace() {
        XCTAssertEqual(words.apply("I um think so."), "I think so.")
        XCTAssertEqual(words.apply("I, um, think so."), "I, think so.")
        XCTAssertEqual(words.apply("I, um, uh, think so."), "I, think so.")
        XCTAssertEqual(words.apply("I think so, um ."), "I think so.")
    }

    func testDeletionAtSentenceStartDropsTheOrphanAndCapitalises() {
        XCTAssertEqual(words.apply("Um, the build passed."), "The build passed.")
        XCTAssertEqual(words.apply("Um, uh, the build passed."), "The build passed.")
        XCTAssertEqual(words.apply("um, the build passed."), "the build passed.")
        XCTAssertEqual(words.apply("It rained. Um, we left."), "It rained. We left.")
    }

    func testDeletionAtTheEndDropsTheDanglingComma() {
        XCTAssertEqual(words.apply("I think so um."), "I think so.")
        XCTAssertEqual(words.apply("I think so, um."), "I think so.")
        XCTAssertEqual(words.apply("I think so, um"), "I think so")
        XCTAssertEqual(words.apply("Thank you."), "")
        XCTAssertEqual(words.apply("Hello. Thank you."), "Hello.")
        XCTAssertEqual(words.apply("Hello. Thank you. The build passed."), "Hello. The build passed.")
    }

    func testDeletionBeforePunctuationJoinsThePreviousWord() {
        XCTAssertEqual(words.apply("Well, um? Yes."), "Well? Yes.")
        XCTAssertEqual(words.apply("It works um; mostly."), "It works; mostly.")
    }

    func testDeletionBeforeANewlineDropsTrailingSpace() {
        XCTAssertEqual(words.apply("First um\nSecond"), "First\nSecond")
    }

    func testCaseIsIgnoredAsThePatternIgnoresIt() {
        XCTAssertEqual(Words("straße -> road").apply("STRASSE, Strasse, STRAẞE"), "road, road, road")
        // Both phrases match "STRAẞE" in the pattern; the longer one comes first.
        XCTAssertEqual(Words("strasse -> one\nstraße -> two").apply("STRAẞE"), "one")
        XCTAssertEqual(Words("is -> was").apply("IS, i\u{17F}"), "was, was")
        XCTAssertEqual(Words("ẹ́ṣọ́ -> Ẹ̀ṣọ́").apply("Ẹ́ṢỌ́"), "Ẹ̀ṣọ́")
        XCTAssertEqual(Words("вода -> water").apply("\u{1C80}ода"), "water")
    }

    func testComposedAndDecomposedLettersStayApartAndTheFirstDuplicateWins() {
        let composed = "kọ́".precomposedStringWithCanonicalMapping, decomposed = composed.decomposedStringWithCanonicalMapping
        XCTAssertEqual(Array(Words("\(composed) -> teach").apply(decomposed).utf8), Array(decomposed.utf8))
        XCTAssertEqual(Words("\(decomposed) -> teach").apply(decomposed), "teach")
        XCTAssertEqual(Words("\(composed) -> teach\n\(decomposed) -> build").apply(composed), "teach")
        XCTAssertEqual(Words("oro -> first\nORO -> second").apply("Oro"), "first")
    }

    func testALongListStaysQuick() {
        let words = Words((0..<500).map { "wrong word\($0) -> Right\($0)" }.joined(separator: "\n"))
        let text = String(repeating: "so we ship wrong word499 and see how it goes ", count: 60)
        let fastest = (0..<5).map { _ in
            ContinuousClock().measure { _ = words.apply(text) }
        }.min()!
        XCTAssertTrue(words.apply(text).hasPrefix("so we ship Right499 and"))
        // About 2 ms; with a capture group per fix it was over 30.
        XCTAssertLessThan(fastest, .milliseconds(12))
    }

    func testOutputIsNeverFixedAgain() {
        XCTAssertEqual(Words("a -> um\num ->").apply("a um"), "um")
    }
}
