import Foundation

/// Which language code Whisper is told to expect.
///
/// The Swift Whisper library does NOT auto-detect: with no language it forces no language token at
/// all, and the output is whatever the decoder happens to fall into. So the engine must always name
/// one, and "Automatic" in Settings has to mean something concrete: the user's first system
/// language.
public enum WhisperLanguage {

    /// Language used when nothing else gives one.
    public static let fallback = "en"

    /// The ISO 639-1 codes (and `haw`, `yue`) Whisper large-v3 was trained on.
    public static let supportedCodes: [String] = [
        "en", "zh", "de", "es", "ru", "ko", "fr", "ja", "pt", "tr", "pl", "ca", "nl", "ar", "sv", "it",
        "id", "hi", "fi", "vi", "he", "uk", "el", "ms", "cs", "ro", "da", "hu", "ta", "no", "th", "ur",
        "hr", "bg", "lt", "la", "mi", "ml", "cy", "sk", "te", "fa", "lv", "bn", "sr", "az", "sl", "kn",
        "et", "mk", "br", "eu", "is", "hy", "ne", "mn", "bs", "kk", "sq", "sw", "gl", "mr", "pa", "si",
        "km", "sn", "yo", "so", "af", "oc", "ka", "be", "tg", "sd", "gu", "am", "yi", "lo", "uz", "fo",
        "ht", "ps", "tk", "nn", "mt", "sa", "lb", "my", "bo", "tl", "mg", "as", "tt", "haw", "ln", "ha",
        "ba", "jw", "su", "yue",
    ]

    /// Codes that other systems use for a language Whisper names differently.
    private static let aliases: [String: String] = [
        "nb": "no", "iw": "he", "jv": "jw", "fil": "tl", "in": "id",
    ]

    /// The code Whisper understands for `tag` ("en-US" -> "en", "nb" -> "no"), or nil when it has
    /// none for that language.
    public static func code(forTag tag: String) -> String? {
        let primary = SpeechLanguageRules.primarySubtag(tag)
        guard !primary.isEmpty else { return nil }
        let mapped = aliases[primary] ?? primary
        return supportedCodes.contains(mapped) ? mapped : nil
    }

    /// The language to tell Whisper: the explicit speech language if it is one Whisper knows, else
    /// the first of the user's preferred system languages that it knows, else English. Never nil.
    ///
    /// - Parameters:
    ///   - explicit: the speech language the user chose in Settings (or the caller's locale), if any.
    ///   - preferred: `Locale.preferredLanguages`, most preferred first.
    public static func resolve(explicit: String?, preferred: [String]) -> String {
        if let explicit, let code = code(forTag: explicit) { return code }
        for tag in preferred {
            if let code = code(forTag: tag) { return code }
        }
        return fallback
    }
}
