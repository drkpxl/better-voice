import Foundation

/// Which speech engine transcribes: the one user-facing model choice the app has.
///
/// The raw value is what `RuntimeConfig` persists under `speech_engine`, so it is a contract: rename
/// a case freely, never its raw value. It lives in Core (not beside `SpeechEngine`) so the
/// persisted-value fallback can be unit-tested without the app target.
public enum SpeechEngineKind: String, CaseIterable, Sendable, Identifiable {
    case parakeet = "parakeet-tdt-v3"
    case whisperLargeV3 = "whisper-large-v3"
    case whisperLargeV3Turbo = "whisper-large-v3-turbo"

    public var id: String { rawValue }

    /// The engine a fresh install starts on, and the fallback for a persisted value this build does
    /// not know (a config written by a newer build must not strand an older one with no engine).
    public static let `default`: SpeechEngineKind = .parakeet

    /// Resolve a persisted raw value. Nil, empty and unknown all yield `default`.
    public static func resolve(_ rawValue: String?) -> SpeechEngineKind {
        rawValue.flatMap(SpeechEngineKind.init(rawValue:)) ?? .default
    }

    /// Product names, deliberately not localized.
    public var displayName: String {
        switch self {
        case .parakeet: return "Parakeet TDT v3"
        case .whisperLargeV3: return "Whisper large-v3"
        case .whisperLargeV3Turbo: return "Whisper large-v3 turbo"
        }
    }

    /// Whether this engine is an OpenAI Whisper model run from a local model folder (as opposed to
    /// Parakeet, which the app downloads and caches itself).
    public var isWhisper: Bool {
        switch self {
        case .parakeet: return false
        case .whisperLargeV3, .whisperLargeV3Turbo: return true
        }
    }
}
