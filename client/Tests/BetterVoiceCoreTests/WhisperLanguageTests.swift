import XCTest
@testable import BetterVoiceCore

final class WhisperLanguageTests: XCTestCase {
    func testExplicitLanguageWins() {
        XCTAssertEqual(WhisperLanguage.resolve(explicit: "de", preferred: ["fr-FR"]), "de")
        XCTAssertEqual(WhisperLanguage.resolve(explicit: "zh-Hans", preferred: ["en-US"]), "zh")
    }

    func testAutomaticUsesFirstPreferredSystemLanguage() {
        XCTAssertEqual(WhisperLanguage.resolve(explicit: nil, preferred: ["es-MX", "en-US"]), "es")
        XCTAssertEqual(WhisperLanguage.resolve(explicit: "", preferred: ["pt-BR"]), "pt")
    }

    func testNeverNilAndFallsBackToEnglish() {
        XCTAssertEqual(WhisperLanguage.resolve(explicit: nil, preferred: []), "en")
        XCTAssertEqual(WhisperLanguage.resolve(explicit: nil, preferred: ["tlh"]), "en")
    }

    func testUnknownPreferredIsSkippedForTheNextKnownOne() {
        XCTAssertEqual(WhisperLanguage.resolve(explicit: nil, preferred: ["tlh", "it-IT"]), "it")
    }

    func testAliases() {
        XCTAssertEqual(WhisperLanguage.code(forTag: "nb-NO"), "no")
        XCTAssertEqual(WhisperLanguage.code(forTag: "iw"), "he")
        XCTAssertEqual(WhisperLanguage.code(forTag: "fil"), "tl")
        XCTAssertNil(WhisperLanguage.code(forTag: ""))
    }
}
