import XCTest
@testable import BetterVoiceCore

final class SpeechEngineKindTests: XCTestCase {
    func testResolveFallsBackToDefaultForMissingOrUnknownValues() {
        XCTAssertEqual(SpeechEngineKind.resolve(nil), .default)
        XCTAssertEqual(SpeechEngineKind.resolve(""), .default)
        XCTAssertEqual(SpeechEngineKind.resolve("an-engine-from-a-newer-build"), .default)
    }

    func testResolveRoundTripsEveryKnownEngine() {
        for kind in SpeechEngineKind.allCases {
            XCTAssertEqual(SpeechEngineKind.resolve(kind.rawValue), kind)
        }
    }

    /// The raw value is persisted in user preferences; changing it would silently reset the choice.
    func testParakeetRawValueIsStable() {
        XCTAssertEqual(SpeechEngineKind.parakeet.rawValue, "parakeet-tdt-v3")
    }

    /// Persisted too: every engine's raw value is a contract.
    func testWhisperRawValuesAreStable() {
        XCTAssertEqual(SpeechEngineKind.whisperLargeV3.rawValue, "whisper-large-v3")
        XCTAssertEqual(SpeechEngineKind.whisperLargeV3Turbo.rawValue, "whisper-large-v3-turbo")
    }

    func testDisplayNames() {
        XCTAssertEqual(SpeechEngineKind.whisperLargeV3.displayName, "Whisper large-v3")
        XCTAssertEqual(SpeechEngineKind.whisperLargeV3Turbo.displayName, "Whisper large-v3 turbo")
    }

    func testParakeetStaysTheDefaultAndOnlyParakeetIsNotWhisper() {
        XCTAssertEqual(SpeechEngineKind.default, .parakeet)
        XCTAssertEqual(SpeechEngineKind.allCases.filter { !$0.isWhisper }, [.parakeet])
        XCTAssertEqual(SpeechEngineKind.allCases.count, 3)
    }
}
