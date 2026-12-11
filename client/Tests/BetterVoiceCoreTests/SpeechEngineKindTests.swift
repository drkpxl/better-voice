import XCTest
@testable import BetterVoiceCore

final class SpeechEngineKindTests: XCTestCase {
    func testSingleBuiltInEngine() {
        XCTAssertEqual(SpeechEngineKind.allCases, [.cohereNano])
        XCTAssertEqual(SpeechEngineKind.default, .cohereNano)
        XCTAssertEqual(SpeechEngineKind.cohereNano.rawValue, "cohere-transcribe-2-nano")
    }
}
