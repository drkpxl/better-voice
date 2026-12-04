import Foundation

/// One transcribed stretch of speech with its span, in whatever time base the caller is using.
public struct TimedSegment: Sendable, Equatable {
    public let text: String
    public let start: TimeInterval
    public let end: TimeInterval

    public init(text: String, start: TimeInterval, end: TimeInterval) {
        self.text = text
        self.start = start
        self.end = end
    }
}

/// Detects Whisper's classic failure: the decoder gets stuck and emits the same few words over and
/// over ("I was married in 17 and I was 17 and I was 17 and ...") until the window is full.
///
/// The Whisper library used here has none of OpenAI's own defences (temperature fallback,
/// compression-ratio and log-probability checks), so one 30 s window in an hour of noisy tape can
/// come out as pure loop. A detector this size is cheap; the cost of a wrong answer is also cheap by
/// design -- the caller re-transcribes the flagged span and only keeps the new result if it no
/// longer loops, so a false positive costs one short re-run and changes nothing if the re-run
/// loops too (real, repeated speech does).
///
/// Two independent measures, either of which flags a segment:
/// 1. **A consecutive run**: some n-word phrase (n = 1...10) repeated back to back at least
///    `minRepeats` times, covering at least `minRunWords` words and either half the segment or
///    `longRunWords` outright. This is the loop signature.
/// 2. **Low trigram diversity**: for a long enough segment, most word trigrams are repeats of
///    earlier ones (the compression-ratio idea, without a compressor). Catches loops that vary a
///    word on each pass and so break measure 1.
///
/// Neither fires on "no, no, no" (3 words, 3 repeats) or on a speaker repeating themselves for
/// emphasis; both need a dozen-plus words of pure repetition.
public enum RepetitionLoopDetector {

    // MARK: - Tuning

    /// Back-to-back copies of the phrase before it counts as a loop.
    public static let minRepeats = 4
    /// Words the run must cover. With `minRepeats` this puts "no no no no no no no no no no no no"
    /// (12 words) at the edge, and "no, no, no, no" (4) well below it.
    public static let minRunWords = 12
    /// A run this long is a loop even inside a long segment of otherwise real text.
    public static let longRunWords = 30
    /// Longest repeating phrase looked for, in words.
    public static let maxPhraseWords = 10
    /// Trigram diversity measure needs at least this many words to mean anything.
    public static let minWordsForDiversity = 30
    /// Share of trigrams that must be distinct, below which a segment counts as a loop. Ordinary
    /// speech sits near 0.95-1.0; the 30 s turbo loop measured near 0.1.
    public static let minDistinctTrigramShare = 0.4
    /// Identical segments back to back that count as a loop (the "Thank you." x N hallucination).
    public static let minIdenticalSegments = 4

    // MARK: - Words

    /// Lowercased words with punctuation stripped; apostrophes inside a word survive.
    public static func words(in text: String) -> [String] {
        var result: [String] = []
        var current = ""
        for ch in text.lowercased() {
            if ch.isLetter || ch.isNumber || ((ch == "'" || ch == "\u{2019}") && !current.isEmpty) {
                current.append(ch)
            } else if !current.isEmpty {
                result.append(current)
                current = ""
            }
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    // MARK: - One segment

    /// Whether the text of one segment (or any block of text) is a repetition loop.
    public static func isLoop(_ text: String) -> Bool {
        reason(forText: text) != nil
    }

    /// Why `text` counts as a loop, or nil when it does not. For log lines.
    public static func reason(forText text: String) -> String? {
        let tokens = words(in: text)
        guard tokens.count >= minRunWords else { return nil }

        if let run = longestRun(in: tokens) {
            let covered = run.phraseWords * run.repeats
            if covered >= minRunWords && (covered * 2 >= tokens.count || covered >= longRunWords) {
                return "\(run.repeats)x a \(run.phraseWords)-word phrase (\(covered) of \(tokens.count) words)"
            }
        }

        if tokens.count >= minWordsForDiversity {
            let share = distinctTrigramShare(tokens)
            if share < minDistinctTrigramShare {
                return String(format: "only %.0f%% distinct trigrams in %d words", share * 100, tokens.count)
            }
        }
        return nil
    }

    /// The phrase repeated most words' worth back to back, as (length in words, copies).
    static func longestRun(in tokens: [String]) -> (phraseWords: Int, repeats: Int)? {
        var best: (phraseWords: Int, repeats: Int)?
        var bestCovered = 0
        let count = tokens.count
        for n in 1...maxPhraseWords {
            guard count >= n * minRepeats else { continue }
            var i = 0
            while i + n * minRepeats <= count {
                var repeats = 1
                while i + (repeats + 1) * n <= count,
                      tokens[(i + repeats * n)..<(i + (repeats + 1) * n)] == tokens[i..<(i + n)] {
                    repeats += 1
                }
                if repeats >= minRepeats, repeats * n > bestCovered {
                    best = (n, repeats)
                    bestCovered = repeats * n
                }
                // Skip past a found run; otherwise advance one word.
                i += repeats >= minRepeats ? repeats * n : 1
            }
        }
        return best
    }

    static func distinctTrigramShare(_ tokens: [String]) -> Double {
        guard tokens.count >= 3 else { return 1 }
        var seen = Set<String>()
        let total = tokens.count - 2
        for i in 0..<total {
            seen.insert(tokens[i] + " " + tokens[i + 1] + " " + tokens[i + 2])
        }
        return Double(seen.count) / Double(total)
    }

    // MARK: - A run of segments

    /// A stretch of consecutive segments flagged as a loop.
    public struct LoopSpan: Sendable, Equatable {
        /// Indices into the segment array, `lowerBound ..< upperBound`.
        public let indices: Range<Int>
        public let reason: String
    }

    /// The loops in `segments`, as index ranges (adjacent flagged segments merged into one).
    ///
    /// A segment is flagged if its own text loops, and a run of at least `minIdenticalSegments`
    /// consecutive segments with identical text is flagged as a whole.
    public static func loopSpans(in segments: [TimedSegment]) -> [LoopSpan] {
        var flagged = [String?](repeating: nil, count: segments.count)

        for (i, segment) in segments.enumerated() {
            if let why = reason(forText: segment.text) { flagged[i] = why }
        }

        var i = 0
        while i < segments.count {
            let key = words(in: segments[i].text).joined(separator: " ")
            var j = i + 1
            while !key.isEmpty, j < segments.count, words(in: segments[j].text).joined(separator: " ") == key { j += 1 }
            if !key.isEmpty, j - i >= minIdenticalSegments {
                for k in i..<j where flagged[k] == nil {
                    flagged[k] = "\(j - i) identical segments in a row"
                }
            }
            i = max(j, i + 1)
        }

        var spans: [LoopSpan] = []
        var k = 0
        while k < flagged.count {
            guard let why = flagged[k] else { k += 1; continue }
            var end = k + 1
            while end < flagged.count, flagged[end] != nil { end += 1 }
            spans.append(LoopSpan(indices: k..<end, reason: why))
            k = end
        }
        return spans
    }

    // MARK: - After a re-run

    /// How many words of text just before a span are compared against a re-run's sentences.
    public static let seamContextWords = 60
    /// A sentence shorter than this is never dropped as a repeat ("Yes." is allowed to recur).
    public static let minRepeatedSentenceWords = 3

    /// Remove the leading sentences of a re-run that merely repeat what was already transcribed just
    /// before the span.
    ///
    /// A loop often begins after the decoder has already written the real words, with timestamps
    /// squeezed into a second or two; re-running the span then transcribes those same words again, so
    /// pasting the re-run in would say them twice. Each leading sentence whose words appear, in
    /// order and contiguously, in the last `seamContextWords` words of `previousText` is dropped, and
    /// the first sentence that does not ends the check.
    ///
    /// The result is sentence-level segments (`WhisperPhrases` interpolation), since a repeated
    /// sentence has to be removable on its own.
    public static func droppingRepeatedLead(
        of replacement: [TimedSegment],
        after previousText: String
    ) -> (kept: [TimedSegment], dropped: Int) {
        let tail = Array(words(in: previousText).suffix(seamContextWords))
        let sentences = WhisperPhrases.phrases(from: replacement)
        var dropped = 0
        for phrase in sentences {
            let w = words(in: phrase.text)
            guard w.count >= minRepeatedSentenceWords, containsRun(tail, w) else { break }
            dropped += 1
        }
        let kept = sentences.dropFirst(dropped).map { TimedSegment(text: $0.text, start: $0.start, end: $0.end) }
        return (Array(kept), dropped)
    }

    private static func containsRun(_ haystack: [String], _ needle: [String]) -> Bool {
        guard !needle.isEmpty, haystack.count >= needle.count else { return false }
        for i in 0...(haystack.count - needle.count) where Array(haystack[i..<(i + needle.count)]) == needle { return true }
        return false
    }
}
