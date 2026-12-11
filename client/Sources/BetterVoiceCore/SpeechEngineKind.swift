import Foundation

/// The speech engine that produced a transcript, stamped on every `Transcript` for provenance.
///
/// There is one engine, Cohere Transcribe 2 Nano, built into the app. The raw value is what older
/// configs persisted under `speech_engine` and what history records carry, so it is a contract:
/// rename the case freely, never its raw value.
public enum SpeechEngineKind: String, CaseIterable, Sendable, Identifiable {
    case cohereNano = "cohere-transcribe-2-nano"

    public var id: String { rawValue }

    public static let `default`: SpeechEngineKind = .cohereNano

    /// Product name, deliberately not localized.
    public var displayName: String { "Cohere Transcribe 2 Nano" }
}
