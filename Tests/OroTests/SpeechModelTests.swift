import XCTest
@testable import Oro
@testable import OroSpeech

private extension SpokenLanguage {
    static let english = SpokenLanguage(rawValue: "en")!
    static let french = SpokenLanguage(rawValue: "fr")!
    static let german = SpokenLanguage(rawValue: "de")!
    static let russian = SpokenLanguage(rawValue: "ru")!
}

final class SpeechModelTests: XCTestCase {
    func testSpeechModelCapabilities() {
        XCTAssertFalse(SpeechModel.v3.isCohere)
        XCTAssertTrue(SpeechModel.v3.supportsLanguages)
        XCTAssertTrue(SpeechModel.v3.supportsWordSpotter)

        XCTAssertFalse(SpeechModel.v2.isCohere)
        XCTAssertFalse(SpeechModel.v2.supportsLanguages)
        XCTAssertTrue(SpeechModel.v2.supportsWordSpotter)

        XCTAssertTrue(SpeechModel.cohere2Nano.isCohere)
        XCTAssertTrue(SpeechModel.cohere2Nano.supportsLanguages)
        XCTAssertFalse(SpeechModel.cohere2Nano.supportsWordSpotter)
        XCTAssertEqual(SpeechModel.cohere2Nano.rawValue, "cohere-2-nano")
        XCTAssertTrue(SpeechModel.cohere2Nano.name.contains("Cohere"))
    }

    func testCohereLanguageMapping() {
        XCTAssertEqual(SpeechModel.cohereLanguage(from: [.english]), .english)
        XCTAssertEqual(SpeechModel.cohereLanguage(from: [.french]), .french)
        XCTAssertEqual(SpeechModel.cohereLanguage(from: [.german]), .german)
        // Multiple or empty languages fall back to auto-detection (nil).
        XCTAssertNil(SpeechModel.cohereLanguage(from: []))
        XCTAssertNil(SpeechModel.cohereLanguage(from: [.english, .french]))
        // Languages outside Cohere's 14-language set fall back to auto-detection.
        XCTAssertNil(SpeechModel.cohereLanguage(from: [.russian]))
    }

    func testCohereSelectableAndActiveLanguages() {
        let supported = SpeechModel.cohere2Nano.selectableLanguages
        XCTAssertTrue(supported.contains(.english))
        XCTAssertFalse(supported.contains(.russian))
        XCTAssertEqual(SpeechModel.cohere2Nano.activeLanguages(from: [.english]), [.english])
        XCTAssertEqual(SpeechModel.cohere2Nano.activeLanguages(from: [.english, .french]), [])
        XCTAssertEqual(SpeechModel.cohere2Nano.activeLanguages(from: [.russian]), [])
        XCTAssertEqual(SpeechModel.v3.activeLanguages(from: [.english, .french]), [.english, .french])
    }

    /// The names are spelled out: they are what people have on disk.
    func testCohereCountsAsDownloadedOnlyWithAWholeSet() throws {
        let new = ["cohere_encoder_v3.mlmodelc", "cohere_decoder_cache_external_v5_int8.mlmodelc",
                   "cohere_cross_kv.mlmodelc", "vocab.json"]
        let old = ["cohere_encoder.mlmodelc", "cohere_decoder_cache_external_v3.mlmodelc", "vocab.json"]

        func exists(_ names: [String]) throws -> Bool {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("oro-cohere-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            for name in names { try Data().write(to: folder.appendingPathComponent(name)) }
            return SpeechModel.cohereModelsExist(in: folder)
        }

        XCTAssertTrue(try exists(new))
        XCTAssertTrue(try exists(old))
        XCTAssertFalse(try exists([]))
        for set in [new, old] {
            for missing in set { XCTAssertFalse(try exists(set.filter { $0 != missing }), "without \(missing)") }
        }
        // The library takes the newest decoder it finds, and that one can't run without cohere_cross_kv.
        XCTAssertFalse(try exists(old + [new[1]]))
        XCTAssertTrue(try exists(old + [new[1], new[2]]))
    }
}
