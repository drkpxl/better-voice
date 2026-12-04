import Foundation

/// Turns Whisper's segments into the phrases the rest of the app consumes.
///
/// Whisper reports one span per *segment*, and a segment is whatever the decoder put between two
/// timestamp tokens: typically 3-8 s, occasionally 25 s, and often several sentences. Speaker
/// attribution assigns each phrase to exactly one speaker (the diarization interval it overlaps most),
/// so a 10 s segment that straddles a speaker change would hand both speakers' words to one of them.
/// To keep the unit small, a segment is cut at sentence-ending punctuation.
///
/// **The inner boundaries are interpolated, not measured.** Whisper gives no word times, so the
/// segment's measured span is shared out across its sentences in proportion to their character
/// counts. A segment's own start and end are real; every cut between them is a guess that is right
/// when speech rate is even and wrong by a second or two when it is not. `Transcript.words` stays
/// empty for the same reason: nothing here may pretend to word-level timing.
public enum WhisperPhrases {

    /// Phrases for `segments`, in order, sentences within a segment contiguous and exactly covering
    /// the segment's span. Segments with no visible text are dropped.
    public static func phrases(from segments: [TimedSegment]) -> [Phrase] {
        var result: [Phrase] = []
        for segment in segments {
            let pieces = sentences(in: segment.text)
            guard !pieces.isEmpty else { continue }
            let start = segment.start
            let end = max(segment.end, segment.start)
            let total = pieces.reduce(0) { $0 + $1.count }
            var consumed = 0
            for piece in pieces {
                let from = start + (end - start) * Double(consumed) / Double(total)
                consumed += piece.count
                // The last piece ends exactly on the segment end: no float drift into the next one.
                let to = consumed == total ? end : start + (end - start) * Double(consumed) / Double(total)
                result.append(Phrase(text: piece, start: from, end: to))
            }
        }
        return result
    }

    // MARK: - Sentences

    /// Words that end in a period without ending a sentence.
    private static let abbreviations: Set<String> = [
        "mr", "mrs", "ms", "dr", "prof", "st", "jr", "sr", "vs", "etc", "inc", "ltd", "co", "mt", "ft",
        "gen", "col", "lt", "sgt", "capt", "rev", "hon", "approx", "dept", "est", "fig",
    ]

    private static let terminators: Set<Character> = [".", "!", "?", "\u{2026}", "\u{3002}", "\u{FF01}", "\u{FF1F}"]
    /// Terminators of scripts written without spaces between sentences, where no whitespace is
    /// required after the mark.
    private static let spacelessTerminators: Set<Character> = ["\u{3002}", "\u{FF01}", "\u{FF1F}"]
    private static let closers: Set<Character> = ["\"", "'", "\u{201D}", "\u{2019}", ")", "]", "\u{300D}", "\u{300F}"]

    /// Split `text` after sentence-ending punctuation, trimmed, none empty.
    ///
    /// Does not split inside "J.C. Penney", "Mr. Smith", "3.5", or before a lowercase word after a
    /// period (the mark was not ending a sentence). `?` and `!` split regardless of what follows.
    public static func sentences(in text: String) -> [String] {
        let chars = Array(text.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !chars.isEmpty else { return [] }

        var pieces: [String] = []
        var start = 0
        var i = 0
        while i < chars.count {
            guard terminators.contains(chars[i]) else { i += 1; continue }

            // Take the whole run of marks and closing quotes: `?!`, `...`, `."`.
            var end = i
            while end + 1 < chars.count, terminators.contains(chars[end + 1]) || closers.contains(chars[end + 1]) { end += 1 }
            let run = chars[i...end]
            let spaceless = run.contains { spacelessTerminators.contains($0) }
            let hardStop = run.contains { $0 == "?" || $0 == "!" } || spaceless

            var next = end + 1
            let atEnd = next >= chars.count
            if !atEnd, !spaceless, !chars[next].isWhitespace {
                // "3.5", "e.g.x": the mark is inside a token.
                i = end + 1
                continue
            }
            while next < chars.count, chars[next].isWhitespace { next += 1 }

            var splits = true
            if !atEnd, !hardStop {
                if let following = chars[next...].first(where: { $0.isLetter || $0.isNumber }), following.isLowercase {
                    splits = false
                }
                if isAbbreviation(before: i, in: chars, from: start) { splits = false }
            }
            if splits {
                let piece = String(chars[start...end]).trimmingCharacters(in: .whitespacesAndNewlines)
                if !piece.isEmpty { pieces.append(piece) }
                start = next
            }
            i = end + 1
        }
        if start < chars.count {
            let tail = String(chars[start...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !tail.isEmpty { pieces.append(tail) }
        }
        return pieces
    }

    /// Whether the period at `index` ends an abbreviation or an initial ("Dr.", "J.", "J.C.").
    private static func isAbbreviation(before index: Int, in chars: [Character], from lowerBound: Int) -> Bool {
        var begin = index
        while begin > lowerBound, !chars[begin - 1].isWhitespace { begin -= 1 }
        let token = String(chars[begin..<index])
        guard !token.isEmpty else { return false }
        // "I." is a whole sentence-final word ("So did I."), not an initial.
        if token == "I" { return false }
        let letters = token.split(separator: ".").map(String.init)
        // Initials: every dot-separated part is a single letter ("J", "J.C", "U.S").
        if letters.allSatisfy({ $0.count == 1 && $0.first?.isLetter == true }) { return true }
        let bare = token.lowercased().filter { $0.isLetter }
        return abbreviations.contains(bare)
    }
}
