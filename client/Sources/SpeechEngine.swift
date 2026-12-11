import Foundation
import BetterVoiceCore

/// The seam every transcription goes through: dictation, the live preview, meeting recordings, file
/// imports and the Shortcuts action.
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

    /// Transcribe captured audio held in memory. The dictation path.
    func transcribe(
        audio: CapturedAudio,
        locale: Locale?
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
}

/// The app's speech engine. One, built in: Cohere Transcribe 2 Nano (see `CohereTranscriber`).
/// Call sites go through here rather than naming the type, so the seam stays the protocol.
@MainActor
enum SpeechEngines {
    static var current: any SpeechEngine { CohereTranscriber.shared }
}
