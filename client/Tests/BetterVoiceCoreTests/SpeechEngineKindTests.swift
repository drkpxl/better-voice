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
}
