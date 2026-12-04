import Foundation
import BetterVoiceCore

/// The seam every transcription goes through: dictation, the live preview, meeting recordings, file
/// imports and the Shortcuts action.
///
/// There was a protocol here once before (`Transcriber`), deleted when the first bake-off left it
/// with a single conformer. It is back because the engine is now a user choice — see
/// `SpeechEngineKind` — and the call sites must not care which one is selected.
///
/// An `Actor` protocol because every engine holds large loaded models plus single-flight
/// preparation state, and none of that is safe to share unserialized.
protocol SpeechEngine: Actor {
    /// Provenance stamped on every `Transcript` (matches `SpeechEngineKind.rawValue`).
    nonisolated var engineID: String { get }

    /// Human-readable description of what a model fetch is doing right now, or nil when idle.
    nonisolated var activity: String? { get }

    /// Whether re-transcribing a trailing window every ~600 ms is cheap enough to drive the live
    /// dictation preview. False turns the preview off for that engine rather than queueing passes
    /// behind each other and delaying the final one.
    nonisolated var supportsLivePreview: Bool { get }

    /// The languages this engine can be told to expect, for the speech-language picker (`code` is
    /// what `RuntimeConfig.speechLanguage` stores).
    nonisolated var supportedLanguages: [(code: String, name: String)] { get }

    /// Models are loaded in memory; `transcribe` will not have to prepare first.
    var isReady: Bool { get }

    /// What the on-disk model cache is doing: the "may I dictate right now?" answer.
    var phase: AsrModelPhase { get async }

    /// Download (first run) and load the models. Idempotent.
    func prepare(progress: (@Sendable (Double) -> Void)?) async throws

    /// Transcribe a file on disk. The meeting/import path: must cope with hour-long audio.
    func transcribe(
        fileURL: URL,
        locale: Locale?,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> Transcript

    /// Transcribe captured audio held in memory. The dictation path. `boostTerms` is a hint an
    /// engine may ignore.
    func transcribe(
        audio: CapturedAudio,
        locale: Locale?,
        boostTerms: [VocabularyBoostTerms.Term]
    ) async throws -> Transcript

    /// Release the loaded models.
    func unload() async
}

extension SpeechEngine {
    func prepare() async throws {
        try await prepare(progress: nil)
    }

    func transcribe(fileURL: URL, locale: Locale?) async throws -> Transcript {
        try await transcribe(fileURL: fileURL, locale: locale, progress: nil)
    }

    func transcribe(audio: CapturedAudio, locale: Locale?) async throws -> Transcript {
        try await transcribe(audio: audio, locale: locale, boostTerms: [])
    }
}

/// Resolves the selected engine and owns switching between them.
@MainActor
enum SpeechEngines {
    /// Called after the selection changes, so the app can re-warm and re-watch the new engine's
    /// model phase. Set once by `AppDelegate`.
    static var onSelectionChange: (() -> Void)?

    #if BENCH
    /// Headless bench override (`--engine <rawValue>`): pins the engine for this process without
    /// touching the persisted preference. Debug builds only.
    static var benchOverride: SpeechEngineKind?
    static var selectedKind: SpeechEngineKind { benchOverride ?? RuntimeConfig.shared.speechEngine }
    #else
    static var selectedKind: SpeechEngineKind { RuntimeConfig.shared.speechEngine }
    #endif

    /// The engine every call site should use. Resolved per call, never cached by the caller, so a
    /// switch in Settings applies to the next dictation or recording without a relaunch.
    static var current: any SpeechEngine { engine(for: selectedKind) }

    static func engine(for kind: SpeechEngineKind) -> any SpeechEngine {
        switch kind {
        case .parakeet: return ParakeetTranscriber.shared
        case .whisperLargeV3: return WhisperTranscriber.largeV3
        case .whisperLargeV3Turbo: return WhisperTranscriber.turbo
        }
    }

    /// Persist a new selection and release the previous engine's models. A transcription already
    /// inside the old engine finishes normally (it holds its own reference); only what is loaded
    /// for the *next* call is dropped.
    static func select(_ kind: SpeechEngineKind) {
        let previous = selectedKind
        guard kind != previous else { return }
        RuntimeConfig.shared.updateTopLevel("speech_engine", kind.rawValue)
        Logger.log("ASR", "Speech engine: \(previous.rawValue) -> \(kind.rawValue)")
        let old = engine(for: previous)
        Task { await old.unload() }
        onSelectionChange?()
    }
}
