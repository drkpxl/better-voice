import Foundation
import BetterVoiceCore

/// App preferences facade. v1 stored these in `~/.better-voice/config.json` with a file-watcher;
/// v2 backs the SAME public API onto `UserDefaults` (one dictionary under `runtimeConfigKey`), so
/// preferences are app-level and independent of the chosen workspace folder. The nested
/// `[String: Any]` shape is preserved verbatim so every consumer ports unchanged.
///
/// Retired vs. v1 (live-capture only): `meeting.audio_source`, `meeting.auto_delete_audio`,
/// `meeting.save_folder` — dropped from the seeded defaults and no longer read. (v1's
/// `hotkey.meeting` — a nested key under `hotkey` — was ALSO dropped at the same time, but a
/// meeting hotkey is back as of the second global hotkey: see the top-level `meeting_hotkey`
/// section below, a sibling of `hotkey` rather than nested inside it.)
///
/// Retired since, and actively DELETED rather than just unread: everything belonging to meeting
/// summaries and Apple Notes, plus the dictation cleanup stage's `polish` section before them.
/// See `RetiredConfig` for the keys and `migrateRetiredKeysIfNeeded` for how they leave an
/// existing install.
@MainActor
final class RuntimeConfig {
    static let shared = RuntimeConfig()

    private static let defaultsKey = "runtimeConfig"
    private var values: [String: Any] = [:]

    /// Meeting mode configuration
    var meetingConfig: [String: Any] {
        values["meeting"] as? [String: Any] ?? [:]
    }

    /// Whether dictation strips discourse fillers ("um", "uh", sentence-opening "so"/"well").
    /// Defaults to TRUE: it is what replaced the removed LLM cleanup stage for that job. See
    /// `FillerStripper`, which is deliberately conservative about ambiguous words.
    var stripFillers: Bool {
        values["strip_fillers"] as? Bool ?? true
    }

    /// Whether the recording HUD shows a live transcript while dictating. Display only — the
    /// inserted text is unaffected. Defaults on.
    var livePreviewEnabled: Bool {
        values["live_preview"] as? Bool ?? true
    }

    /// Whether a live meeting recording asks "stop recording?" after a stretch with no speech on
    /// either track (`MeetingSilenceWatcher`). Never stops anything by itself. Defaults on.
    var askToStopOnSilenceEnabled: Bool {
        values["ask_to_stop_on_silence"] as? Bool ?? true
    }

    /// The language people speak to the engine, as a code ("en", "de", …), or nil for Automatic.
    /// Parakeet v3 identifies the language itself; an explicit choice only stops it emitting
    /// wrong-alphabet tokens on short, ambiguous clips (FluidAudio's script filter), and decides
    /// whether the English filler pass runs (`SpeechLanguageRules`).
    var speechLanguage: String? {
        (values["speech_language"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Whether dictation's English filler pass should run for the current speech language.
    var fillerStrippingActive: Bool {
        stripFillers && SpeechLanguageRules.fillerStrippingApplies(
            speechLanguage: speechLanguage,
            preferredLanguages: Locale.preferredLanguages
        )
    }

    /// The selected speech engine. Absent or unrecognized falls back to the default; written only
    /// through `SpeechEngines.select`, which also releases the previous engine's models.
    var speechEngine: SpeechEngineKind {
        SpeechEngineKind.resolve(values["speech_engine"] as? String)
    }

    /// The folder holding the Whisper model folders (`<root>/mlx-community/whisper-large-v3-turbo`, ...),
    /// as the user typed or chose it; nil/blank means the default (`~/.omlx/models`, oMLX's own model
    /// directory). Read through `WhisperModels.root()`, which expands `~` and resolves symlinks.
    var whisperModelsRoot: String? {
        (values["models_root"] as? String).flatMap { $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0 }
    }

    /// `speechLanguage` as a `Locale`, for the transcriber's `locale:` parameter.
    var speechLocale: Locale? { speechLanguage.map { Locale(identifier: $0) } }

    /// Whether dictation boosts vocabulary terms acoustically (`VocabularyBooster`). Only has an
    /// effect when the vocabulary has terms.
    var vocabularyBoostEnabled: Bool {
        values["vocab_boost"] as? Bool ?? true
    }

    /// A top-level Boolean preference by key (for simple toggles that need no dedicated property).
    func bool(_ key: String, default defaultValue: Bool) -> Bool {
        values[key] as? Bool ?? defaultValue
    }

    /// Dictation hotkey configuration.
    var hotKeyConfig: [String: Any] {
        values["hotkey"] as? [String: Any] ?? [:]
    }

    /// Meeting hotkey configuration (toggles `MeetingCoordinator.toggleMeeting()`) — a sibling
    /// top-level section, independent of `hotKeyConfig`/`hotkey` above. Empty on installs that
    /// predate the second hotkey; `HotKeyConfig.load(from:fallback:)` handles that by falling
    /// back to `.meetingDefault` rather than treating an empty dict as "unset -> dictation's
    /// default", which would silently collide the two bindings.
    var meetingHotKeyConfig: [String: Any] {
        values["meeting_hotkey"] as? [String: Any] ?? [:]
    }

    /// The user's own name, used to label their own voice in transcripts instead of the generic
    /// "You" (see `SpeakerLabeling.swift`'s `localLabel` parameter). Empty/unset -> nil.
    var userName: String? {
        (values["user_name"] as? String).flatMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : $0 }
    }

    /// Highest onboarding version the user has completed.
    var onboardingVersion: Int {
        values["onboarding_version"] as? Int ?? 0
    }

    /// The directory the Save panel last wrote a transcript into, so the next Save starts there.
    var lastTranscriptSaveDirectory: URL? {
        (values["transcript_save_dir"] as? String).map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func setLastTranscriptSaveDirectory(_ url: URL) {
        updateTopLevel("transcript_save_dir", url.path)
    }

    /// Persist a new dictation hotkey configuration (called when the settings window saves).
    /// Merges into the existing section so sibling keys aren't dropped.
    func updateHotKeyConfig(_ dict: [String: Any]) {
        var merged = hotKeyConfig
        for (key, value) in dict { merged[key] = value }
        values["hotkey"] = merged
        save()
    }

    /// Persist a new meeting hotkey configuration (called when the settings window saves).
    /// Companion to `updateHotKeyConfig`, same merge-not-overwrite behavior.
    func updateMeetingHotKeyConfig(_ dict: [String: Any]) {
        var merged = meetingHotKeyConfig
        for (key, value) in dict { merged[key] = value }
        values["meeting_hotkey"] = merged
        save()
    }

    /// Write/overwrite a top-level config section (e.g. "meeting"), and persist it.
    func updateSection(_ key: String, _ dict: [String: Any]) {
        values[key] = dict
        save()
    }

    /// Write/overwrite a top-level scalar config value (e.g. "user_name"). Pass nil to delete the key.
    func updateTopLevel(_ key: String, _ value: Any?) {
        if let value {
            values[key] = value
        } else {
            values.removeValue(forKey: key)
        }
        save()
    }

    private init() {
        load()
    }

    private func load() {
        if let stored = UserDefaults.standard.dictionary(forKey: Self.defaultsKey), !stored.isEmpty {
            values = stored
            migrateRetiredKeysIfNeeded()
            migrateSegmentKeysIfNeeded()
            Logger.log("Config", "Loaded preferences from UserDefaults")
            return
        }
        // First run — seed the defaults.
        let defaults: [String: Any] = [
            "meeting": [
                // Segment grouping thresholds (`SegmentBuffer`). Named `l2_*` until the LLM cleanup
                // stage they bounded was deleted; `migrateSegmentKeysIfNeeded` carries old values across.
                "segment_pause_sec": 1.5,
                "segment_max_chars": 200,
                "segment_min_chars": 30,
            ],
            // Sourced from HotKeyConfig's own defaults (not re-literaled here) so the seeded
            // UserDefaults dict can never drift from what `HotKeyConfig.default`/`.meetingDefault`
            // actually describe.
            "hotkey": HotKeyConfig.default.toDictionary(),
            "meeting_hotkey": HotKeyConfig.meetingDefault.toDictionary(),
            "onboarding_version": 0
        ]
        values = defaults
        save()
        // Preferences can be wiped while the Keychain item survives (a reset, a restored profile),
        // which would leave the credential orphaned with nothing to point at it. Deleting an item
        // that isn't there is a harmless no-op.
        deleteRetiredKeychainItem()
    }

    /// One-time migration for installs that predate the removal of meeting summaries and Apple
    /// Notes: drops every key only those features read (`RetiredConfig` owns the list) and deletes
    /// the provider API key from the Keychain.
    ///
    /// The Keychain item is a credential the user can no longer see or clear from any screen, so it
    /// must not be left behind. Unrepeatable by construction: the provider section that signals "an
    /// old install that may have a key" is the thing removed, so a second launch finds nothing to
    /// act on. The one exception is a delete that fails (locked keychain, a prompt the user
    /// declined): `RetiredConfig.keychainCleanupMarker` records that it is still owed and is
    /// cleared only once the delete succeeds, so it is retried (a few launches) rather than forgotten.
    ///
    /// `onboarding_version` is deliberately left alone: people who finished onboarding are not
    /// sent through it again because two of its screens no longer exist.
    private func migrateRetiredKeysIfNeeded() {
        let outcome = RetiredConfig.strip(values)
        guard outcome.changed || outcome.keychainCleanupNeeded else { return }

        if outcome.changed {
            values = outcome.values
            save()
            Logger.log("Config", "Removed retired preferences: \(outcome.removed.joined(separator: ", "))")
        }
        if outcome.keychainCleanupNeeded {
            deleteRetiredKeychainItem()
        }
    }

    /// Delete the retired API key from the Keychain. The attempt is counted and persisted before it
    /// is made, so a crash or failure between here and the delete can't lose the obligation, and the
    /// marker is removed only once the item is confirmed gone (`RetiredConfig` bounds the retries).
    private func deleteRetiredKeychainItem() {
        let attempts = values[RetiredConfig.keychainCleanupMarker] as? Int ?? 0
        values[RetiredConfig.keychainCleanupMarker] = attempts + 1
        save()
        if LegacyKeychain.deleteSummarizationApiKey() {
            values.removeValue(forKey: RetiredConfig.keychainCleanupMarker)
            save()
            Logger.log("Config", "Retired summarization API key is gone from the Keychain")
        } else {
            Logger.log("Config", "Couldn't delete the retired summarization API key from the Keychain; attempt \(attempts + 1) of \(RetiredConfig.maxKeychainCleanupAttempts)")
        }
    }

    /// Rename `meeting.l2_*` to `meeting.segment_*`. These are `SegmentBuffer`'s grouping thresholds;
    /// they were named for the LLM cleanup stage whose input they used to bound, and kept that name
    /// after the stage was deleted, which left the config describing a pipeline the app no longer has.
    ///
    /// Values are carried over rather than reset because they are user-tunable and a silent revert to
    /// defaults would change how transcripts are chunked with no visible cause. Deleting the old keys
    /// makes this unrepeatable, so a later hand-edit of a `segment_*` value cannot be overwritten by a
    /// stale `l2_*` sibling on the next launch.
    private func migrateSegmentKeysIfNeeded() {
        guard var meeting = values["meeting"] as? [String: Any] else { return }
        let renames = [
            ("l2_flush_on_pause_sec", "segment_pause_sec"),
            ("l2_flush_on_chars", "segment_max_chars"),
            ("l2_min_chars", "segment_min_chars"),
        ]
        guard renames.contains(where: { meeting[$0.0] != nil }) else { return }

        for (old, new) in renames {
            guard let value = meeting[old] else { continue }
            // An existing `segment_*` value is the newer of the two and wins (a
            // downgrade-then-upgrade config carries both).
            if meeting[new] == nil { meeting[new] = value }
            meeting.removeValue(forKey: old)
        }
        values["meeting"] = meeting
        Logger.log("Config", "Migrated meeting.l2_* segmentation keys to meeting.segment_*")
        save()
    }

    private func save() {
        UserDefaults.standard.set(values, forKey: Self.defaultsKey)
    }
}
