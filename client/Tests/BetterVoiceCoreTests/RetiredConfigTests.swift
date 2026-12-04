import XCTest
@testable import BetterVoiceCore

final class RetiredConfigTests: XCTestCase {

    /// A preferences dictionary shaped like a 1.2.x install that used summaries and Notes.
    private func legacyConfig() -> [String: Any] {
        [
            "language": "en",
            "personal_context_enabled": true,
            "speech_language": "de",
            "user_name": "Steven",
            "onboarding_version": 4,
            "hotkey": ["key": "space"],
            "meeting_hotkey": ["key": "m"],
            "notes": ["account": "iCloud", "transcriptsFolderId": "x"],
            "meeting": [
                "segment_pause_sec": 2.0,
                "segment_max_chars": 150,
                "default_type": "standup",
                "summarization": [
                    "enabled": true,
                    "server": ["api": "ollama", "endpoint": "http://localhost:11434"],
                ],
            ] as [String: Any],
        ]
    }

    func test_removesEveryRetiredKey() {
        let out = RetiredConfig.strip(legacyConfig())
        XCTAssertNil(out.values["notes"])
        XCTAssertNil(out.values["personal_context_enabled"])
        XCTAssertNil(out.values["language"])
        let meeting = out.values["meeting"] as? [String: Any]
        XCTAssertNil(meeting?["summarization"])
        XCTAssertNil(meeting?["default_type"])
        XCTAssertEqual(Set(out.removed), ["notes", "personal_context_enabled", "language", "meeting.summarization", "meeting.default_type"])
        XCTAssertTrue(out.changed)
    }

    func test_keepsWhatTheAppStillReads() {
        let out = RetiredConfig.strip(legacyConfig())
        XCTAssertEqual(out.values["user_name"] as? String, "Steven")
        XCTAssertEqual(out.values["speech_language"] as? String, "de")
        XCTAssertEqual(out.values["onboarding_version"] as? Int, 4)
        XCTAssertNotNil(out.values["hotkey"])
        XCTAssertNotNil(out.values["meeting_hotkey"])
        let meeting = out.values["meeting"] as? [String: Any]
        XCTAssertEqual(meeting?["segment_pause_sec"] as? Double, 2.0)
        XCTAssertEqual(meeting?["segment_max_chars"] as? Int, 150)
    }

    func test_aProviderSectionMeansTheKeychainNeedsCleaning() {
        XCTAssertTrue(RetiredConfig.strip(legacyConfig()).keychainCleanupNeeded)
    }

    func test_olderProviderSectionsAlsoTriggerCleanup() {
        XCTAssertTrue(RetiredConfig.strip(["server": ["api": "openai", "api_key": "sk-x"]]).keychainCleanupNeeded)
        XCTAssertTrue(RetiredConfig.strip(["polish": ["enabled": true]]).keychainCleanupNeeded)
    }

    func test_removesTheOldSharedServerAndPolishSections() {
        let out = RetiredConfig.strip(["server": ["api_key": "sk-x"], "polish": [:] as [String: Any], "user_name": "S"])
        XCTAssertNil(out.values["server"])
        XCTAssertNil(out.values["polish"])
        XCTAssertEqual(out.values["user_name"] as? String, "S")
    }

    func test_isIdempotent() {
        let first = RetiredConfig.strip(legacyConfig())
        let second = RetiredConfig.strip(first.values)
        XCTAssertFalse(second.changed)
        XCTAssertTrue(second.removed.isEmpty)
        XCTAssertFalse(second.keychainCleanupNeeded, "once the provider section is gone there is nothing left to trigger a cleanup")
    }

    func test_freshInstallConfigIsUntouchedAndNeedsNoKeychainWork() {
        let fresh: [String: Any] = [
            "meeting": ["segment_pause_sec": 1.5, "segment_max_chars": 200, "segment_min_chars": 30],
            "hotkey": ["key": "space"],
            "onboarding_version": 0,
        ]
        let out = RetiredConfig.strip(fresh)
        XCTAssertFalse(out.changed)
        XCTAssertFalse(out.keychainCleanupNeeded)
        XCTAssertEqual((out.values as NSDictionary), (fresh as NSDictionary))
    }

    func test_emptyConfigIsSafe() {
        let out = RetiredConfig.strip([:])
        XCTAssertFalse(out.changed)
        XCTAssertFalse(out.keychainCleanupNeeded)
    }

    func test_aPendingCleanupMarkerKeepsRequestingCleanup() {
        let out = RetiredConfig.strip([RetiredConfig.keychainCleanupMarker: 1])
        XCTAssertTrue(out.keychainCleanupNeeded)
        XCTAssertFalse(out.changed)
        XCTAssertEqual(out.values[RetiredConfig.keychainCleanupMarker] as? Int, 1, "the marker is the caller's to clear, after the delete succeeds")
    }

    func test_cleanupStopsAfterTheAttemptLimit() {
        let spent = RetiredConfig.maxKeychainCleanupAttempts
        XCTAssertFalse(RetiredConfig.strip([RetiredConfig.keychainCleanupMarker: spent]).keychainCleanupNeeded)
        XCTAssertTrue(RetiredConfig.strip([RetiredConfig.keychainCleanupMarker: spent - 1]).keychainCleanupNeeded)
    }

    func test_aMeetingSectionWithoutRetiredKeysIsLeftAlone() {
        let out = RetiredConfig.strip(["meeting": ["segment_min_chars": 30]])
        XCTAssertFalse(out.changed)
    }
}
