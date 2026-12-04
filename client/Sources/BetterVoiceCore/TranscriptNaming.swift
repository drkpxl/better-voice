import Foundation

/// Deterministic names for a finished transcript: the document title, and the default file name
/// the safety copy and the Save panel start from. Pure and locale-independent, so the same
/// recording always gets the same name whatever the device's region settings are.
///
/// There is no generated title. A live recording is named after when it happened; an imported file
/// keeps the name of the file it came from.
public enum TranscriptNaming {

    /// Where a transcript came from.
    public enum Source: Equatable, Sendable {
        /// Recorded live from the menu bar, the meeting hotkey or a Shortcuts action.
        case liveRecording
        /// Transcribed from an audio file; `name` is the file's last path component.
        case importedFile(name: String)
    }

    /// The word a live recording's file name carries after its timestamp.
    private static let liveFileStem = "Meeting"
    /// Longest file-name stem kept, so a pathological source name can't push the path past what
    /// the file system accepts.
    public static let maxStemLength = 80

    /// Live: `"Meeting - Dec 4, 2026 at 2:30 PM"`. Import: the source file's name without its
    /// extension (`"Interview.m4a"` -> `"Interview"`), falling back to the live form when the name
    /// is empty.
    public static func title(for source: Source, date: Date, timeZone: TimeZone = .current) -> String {
        if case .importedFile(let name) = source, let stem = fileStem(of: name) { return stem }
        return "Meeting - \(format(date, "MMM d, yyyy 'at' h:mm a", timeZone: timeZone))"
    }

    /// The default file name, always ending in `.md`: `"2026-12-04 1430 Meeting.md"` for a live
    /// recording, `"2026-12-04 1430 Interview.md"` for an import of `Interview.m4a`. The timestamp
    /// is when the transcript was made, which keeps repeated imports of one file apart.
    public static func fileName(for source: Source, date: Date, timeZone: TimeZone = .current) -> String {
        let stem: String
        switch source {
        case .liveRecording:
            stem = liveFileStem
        case .importedFile(let name):
            stem = fileStem(of: name) ?? liveFileStem
        }
        return "\(format(date, "yyyy-MM-dd HHmm", timeZone: timeZone)) \(stem).md"
    }

    /// `name` made safe as one path component: path separators, colons (Finder shows them as
    /// slashes) and control characters become `-`, whitespace runs collapse, leading dots and
    /// surrounding space are dropped, and the result is capped at `maxLength`. Empty when nothing
    /// usable is left.
    public static func sanitizedFileComponent(_ name: String, maxLength: Int = maxStemLength) -> String {
        var out = ""
        var lastWasSpace = false
        for scalar in name.unicodeScalars {
            // Whitespace first: tab and newline are also control characters.
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                if !lastWasSpace { out.append(" ") }
                lastWasSpace = true
            } else if scalar == "/" || scalar == "\\" || scalar == ":" || CharacterSet.controlCharacters.contains(scalar) {
                out.append("-")
                lastWasSpace = false
            } else {
                out.unicodeScalars.append(scalar)
                lastWasSpace = false
            }
        }
        var trimmed = out.trimmingCharacters(in: .whitespaces)
        while trimmed.hasPrefix(".") { trimmed.removeFirst() }
        trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        if trimmed.count > maxLength {
            trimmed = String(trimmed.prefix(maxLength)).trimmingCharacters(in: .whitespaces)
        }
        return trimmed
    }

    /// `name` unchanged if `isTaken` says it is free, otherwise the first of `"<stem> 2.<ext>"`,
    /// `"<stem> 3.<ext>"`, ... that is. Used so a new transcript never overwrites an earlier one
    /// that happens to share a minute and a source name.
    public static func uniqueFileName(_ name: String, isTaken: (String) -> Bool) -> String {
        guard isTaken(name) else { return name }
        let (stem, ext) = splitExtension(name)
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) \(n)" : "\(stem) \(n).\(ext)"
            if !isTaken(candidate) { return candidate }
            n += 1
        }
    }

    // MARK: - Private

    /// The sanitized name of a file without its extension, or nil if nothing usable remains.
    private static func fileStem(of fileName: String) -> String? {
        let cleaned = sanitizedFileComponent(splitExtension(fileName).stem)
        return cleaned.isEmpty ? nil : cleaned
    }

    /// Splits `"call.2026.11.30.wav"` into `("call.2026.11.30", "wav")`. Done by hand rather than
    /// through `URL`, which would read an embedded `/` as a directory and an empty name as the
    /// current directory. A trailing part counts as an extension only if it is 1-5 letters or
    /// digits and something precedes it, so `"v1.5 notes"` stays whole.
    private static func splitExtension(_ name: String) -> (stem: String, ext: String) {
        guard let dot = name.lastIndex(of: "."), dot != name.startIndex else { return (name, "") }
        let ext = name[name.index(after: dot)...]
        guard (1...5).contains(ext.count), ext.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            return (name, "")
        }
        return (String(name[..<dot]), String(ext))
    }

    /// A fresh formatter per call: `DateFormatter` is not thread-safe and this is public,
    /// unisolated API. `en_US_POSIX` + Gregorian pins the output; the time zone is the caller's
    /// (default: the device's), because a meeting's date should read as the day it happened locally.
    private static func format(_ date: Date, _ pattern: String, timeZone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }
}
