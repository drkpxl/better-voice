import Foundation
import BetterVoiceCore

/// Where the Whisper models are, resolved against the user's settings. The pure decisions live in
/// `WhisperModelLocator`; this adds the one app-side input, the configured models root.
enum WhisperModels {
    /// The models root with `~` expanded and symlinks resolved.
    @MainActor
    static func root() -> String {
        WhisperModelLocator.modelsRoot(configured: RuntimeConfig.shared.whisperModelsRoot)
    }

    /// Where `kind`'s model is, from the main actor (the Settings picker).
    @MainActor
    static func location(for kind: SpeechEngineKind) -> WhisperModelLocator.Location {
        WhisperModelLocator.locate(kind, root: root())
    }

    /// Where `kind`'s model is, from anywhere (the engine actors).
    static func currentLocation(for kind: SpeechEngineKind) async -> WhisperModelLocator.Location {
        let root = await MainActor.run { root() }
        return WhisperModelLocator.locate(kind, root: root)
    }
}
