import Foundation

/// The rules for stripping preference keys that only deleted features read (meeting summaries,
/// the LLM provider, Apple Notes, personal context), applied to the persisted preferences
/// dictionary. Pure, so the rules are tested; `RuntimeConfig` applies them on load and owns the
/// Keychain side effect.
///
/// Stripped rather than left inert, for the reasons `RuntimeConfig` gives for earlier retirements:
/// `save()` rewrites the whole dictionary, so an unread section would be re-persisted forever; and
/// the old provider sections held connection details (and, in older versions, an API key) that no
/// screen can show or clear any more.
public enum RetiredConfig {

    /// Top-level keys that existed only for retired features.
    ///
    /// `server` and `polish` are older still (the single shared provider section and the dictation
    /// cleanup stage) and may survive on an install that skipped intermediate versions.
    /// `language` was the "Summary language" picker's value; transcription uses `speech_language`.
    public static let topLevelKeys = [
        "notes",
        "personal_context_enabled",
        "language",
        "server",
        "polish",
    ]

    /// Keys under `meeting` that existed only for retired features.
    public static let meetingKeys = ["summarization", "default_type"]

    /// Counts the attempts made to delete the leftover Keychain item, and is removed once it is
    /// gone. While it is present and below `maxKeychainCleanupAttempts`, a delete that failed
    /// (locked keychain, a prompt the user declined) is retried on the next launch instead of being
    /// forgotten along with the key that recorded the need.
    public static let keychainCleanupMarker = "keychain_cleanup_attempts"

    /// Launches to keep trying for. An item this app can never delete (created under a different
    /// signing identity, say) must not raise a Keychain prompt on every launch forever.
    public static let maxKeychainCleanupAttempts = 3

    public struct Outcome {
        public let values: [String: Any]
        /// Dotted paths of what was removed, for the log.
        public let removed: [String]
        /// A credential may still be sitting in the Keychain: a provider section was found, or an
        /// earlier cleanup attempt never finished (and hasn't used up its attempts).
        public let keychainCleanupNeeded: Bool
        public var changed: Bool { !removed.isEmpty }
    }

    /// Returns `input` without the retired keys. Idempotent: a second pass over its own output
    /// removes nothing, and on a dictionary that never had them (a fresh install) it is a no-op.
    public static func strip(_ input: [String: Any]) -> Outcome {
        var values = input
        var removed: [String] = []
        var providerSeen = false

        for key in topLevelKeys where values[key] != nil {
            values.removeValue(forKey: key)
            removed.append(key)
            if key == "server" || key == "polish" { providerSeen = true }
        }

        if var meeting = values["meeting"] as? [String: Any] {
            var touched = false
            for key in meetingKeys where meeting[key] != nil {
                meeting.removeValue(forKey: key)
                removed.append("meeting.\(key)")
                touched = true
                if key == "summarization" { providerSeen = true }
            }
            if touched { values["meeting"] = meeting }
        }

        let attempts = input[keychainCleanupMarker] as? Int
        let pending = attempts.map { $0 < maxKeychainCleanupAttempts } ?? false
        return Outcome(values: values, removed: removed, keychainCleanupNeeded: providerSeen || pending)
    }
}
