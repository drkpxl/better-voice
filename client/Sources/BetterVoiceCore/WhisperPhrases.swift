import Foundation

/// Turns Whisper's segments into the phrases the rest of the app consumes.
///
/// Whisper reports one span per *segment*, and a segment is whatever the decoder put between two
/// timestamp tokens: typically 3-8 s, occasionally 25 s, and often several sentences. Speaker
/// attribution assigns each phrase to exactly one speaker (the diarization interval it overlaps most),
/// so a 10 s segment that straddles a speaker change would hand both speakers' words to one of them.
/// To keep the unit small, a segment is cut at sentence-ending punctuation.
///
/// A sentence that is still long (`maxPhraseSeconds`) is cut again, because Whisper does not always
/// punctuate: on noisy speech it will write 25 seconds as one run-on with no full stop, and if that
/// straddles a speaker change the whole run goes to whoever spoke more of it (measured on the
/// two-speaker oral-history tape: one 24.6 s turbo segment put a speaker's first sentence under the
/// other speaker). The cut prefers a comma, then a conjunction, then any space, nearest the even
/// split.
///
/// **The inner boundaries are interpolated, not measured.** Whisper gives no word times, so the
/// segment's measured span is shared out across its sentences (and long sentences across their
/// pieces) in proportion to character counts. A segment's own start and end are real; every cut
/// between them is a guess that is right when speech rate is even and wrong by a second or two when
/// it is not. `Transcript.words` stays empty for the same reason: nothing here may pretend to
/// word-level timing.
public enum WhisperPhrases {

    /// A sentence or run-on longer than this is cut into pieces of about this length. Typical
    /// phrases from Parakeet's pause-based segmentation are 3-4 s with a 90th percentile near 7 s.
    public static let maxPhraseSeconds: TimeInterval = 8

    /// Phrases for `segments`, in order, sentences within a segment contiguous and exactly covering
    /// the segment's span. Segments with no visible text are dropped.
    public static func phrases(from segments: [TimedSegment], maxPhraseSeconds: TimeInterval = WhisperPhrases.maxPhraseSeconds) -> [Phrase] {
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
                result.append(contentsOf: cutIfLong(Phrase(text: piece, start: from, end: to), maxSeconds: maxPhraseSeconds))
            }
        }
        return result
    }

    // MARK: - Long sentences

    /// Words before which a clause can start, used as second-choice cut points.
    private static let clauseStarters: Set<String> = ["and", "but", "so", "then", "because", "which", "when", "while", "although", "though", "or"]

    /// Cut `phrase` into pieces of about `maxSeconds`, or return it unchanged when it is shorter (or
    /// has too few words to cut meaningfully).
    static func cutIfLong(_ phrase: Phrase, maxSeconds: TimeInterval) -> [Phrase] {
        let duration = phrase.end - phrase.start
        guard maxSeconds > 0, duration > maxSeconds else { return [phrase] }
        let chars = Array(phrase.text)
        let parts = Int((duration / maxSeconds).rounded(.up))
        guard parts >= 2, chars.count >= parts * 12 else { return [phrase] }

        // Candidate cut positions: an index `i` means "the new piece starts at chars[i]".
        var comma: [Int] = [], clause: [Int] = [], space: [Int] = []
        for i in 1..<chars.count where chars[i] != " " && chars[i - 1] == " " {
            var before = i - 2
            while before >= 0, chars[before] == " " { before -= 1 }
            if before >= 0, ",;:\u{2014}\u{2013}".contains(chars[before]) {
                comma.append(i)
            } else {
                var end = i
                while end < chars.count, chars[end].isLetter { end += 1 }
                if clauseStarters.contains(String(chars[i..<end]).lowercased()) { clause.append(i) } else { space.append(i) }
            }
        }

        let slice = Double(chars.count) / Double(parts)
        let window = slice * 0.35
        var cuts: [Int] = []
        var lowest = 0
        for k in 1..<parts {
            let target = Int((slice * Double(k)).rounded())
            func nearest(_ list: [Int]) -> Int? {
                list.filter { $0 > lowest && abs($0 - target) <= Int(window) }.min { abs($0 - target) < abs($1 - target) }
            }
            guard let cut = nearest(comma) ?? nearest(clause) ?? nearest(space) else { continue }
            cuts.append(cut)
            lowest = cut
        }
        guard !cuts.isEmpty else { return [phrase] }

        var pieces: [(String, Int, Int)] = []
        var from = 0
        for cut in cuts + [chars.count] {
            let text = String(chars[from..<cut]).trimmingCharacters(in: .whitespaces)
            if !text.isEmpty { pieces.append((text, from, cut)) }
            from = cut
        }
        let total = Double(chars.count)
        return pieces.enumerated().map { index, piece in
            let start = phrase.start + duration * Double(piece.1) / total
            let end = index == pieces.count - 1 ? phrase.end : phrase.start + duration * Double(piece.2) / total
            return Phrase(text: piece.0, start: start, end: end)
        }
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
