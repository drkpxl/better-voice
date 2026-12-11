import Foundation

/// Pure audio arithmetic for driving Whisper over long files: where to cut, where speech actually
/// is, and whether a stretch is digital silence. All of it works on 16 kHz mono `Float` samples held
/// by the caller; nothing here copies the audio.
public enum AudioBlockPlanner {

    // MARK: - Tuning

    /// Block length aimed for. About 5 minutes keeps each `generate` call short enough to report
    /// real progress and honour cancellation between calls (a turbo block takes ~2 s, large-v3 ~7 s
    /// on the development machine) while being long enough that the 30 s windows inside it
    /// amortize their setup.
    public static let defaultTargetSeconds: TimeInterval = 300
    /// Half-width of the window around each target boundary searched for the quietest point.
    public static let defaultSearchSeconds: TimeInterval = 20
    /// A final block shorter than this is folded into the previous one instead of standing alone, so
    /// no block is ever a few seconds of tail.
    public static let defaultMinTailSeconds: TimeInterval = 60

    /// Energy frame for the quiet-point search. Short enough to land in a gap between words,
    /// smoothed over `smoothingFrames` so a single quiet dip inside a word does not win.
    static let frameSeconds: TimeInterval = 0.02
    static let smoothingFrames = 15

    // MARK: - Plan

    /// Cut `0..<sampleCount` into blocks of about `targetSeconds`, each boundary moved to the
    /// quietest point within `searchSeconds` either side of its target so a cut falls in a pause, not
    /// through a word.
    ///
    /// Returns contiguous, non-overlapping sample ranges covering all of `samples`. A file at most
    /// `targetSeconds + minTailSeconds` long is one block. Empty input gives no blocks.
    public static func plan(
        samples: [Float],
        sampleRate: Int,
        targetSeconds: TimeInterval = defaultTargetSeconds,
        searchSeconds: TimeInterval = defaultSearchSeconds,
        minTailSeconds: TimeInterval = defaultMinTailSeconds
    ) -> [Range<Int>] {
        let total = samples.count
        guard total > 0 else { return [] }
        let target = max(1, Int(targetSeconds * Double(sampleRate)))
        let search = Int(searchSeconds * Double(sampleRate))
        let minTail = Int(minTailSeconds * Double(sampleRate))

        var blocks: [Range<Int>] = []
        var position = 0
        while total - position > target + minTail {
            let ideal = position + target
            let lo = max(position + target / 2, ideal - search)
            let hi = min(total - minTail, ideal + search)
            let cut = hi > lo ? quietestPoint(in: samples, from: lo, to: hi, sampleRate: sampleRate, near: ideal) : ideal
            blocks.append(position..<cut)
            position = cut
        }
        blocks.append(position..<total)
        return blocks
    }

    /// The sample index in `from..<to` with the lowest smoothed energy; ties (digital silence) go to
    /// the one closest to `ideal`.
    public static func quietestPoint(in samples: [Float], from: Int, to: Int, sampleRate: Int, near ideal: Int) -> Int {
        let frame = max(1, Int(frameSeconds * Double(sampleRate)))
        let lo = max(0, from)
        let hi = min(samples.count, to)
        guard hi - lo > frame else { return min(max(ideal, lo), hi) }

        let frameCount = (hi - lo) / frame
        var energy = [Double](repeating: 0, count: frameCount)
        samples.withUnsafeBufferPointer { buf in
            for f in 0..<frameCount {
                var sum = 0.0
                let base = lo + f * frame
                for i in base..<(base + frame) { sum += Double(buf[i]) * Double(buf[i]) }
                energy[f] = sum / Double(frame)
            }
        }

        // Moving average over `smoothingFrames`, centred.
        let half = smoothingFrames / 2
        var best = frameCount / 2
        var bestValue = Double.infinity
        var bestDistance = Int.max
        // Prefix sums keep this linear.
        var prefix = [Double](repeating: 0, count: frameCount + 1)
        for f in 0..<frameCount { prefix[f + 1] = prefix[f] + energy[f] }
        for f in 0..<frameCount {
            let a = max(0, f - half)
            let b = min(frameCount, f + half + 1)
            let mean = (prefix[b] - prefix[a]) / Double(b - a)
            let centre = lo + f * frame + frame / 2
            let distance = abs(centre - ideal)
            // Equal within float noise counts as a tie.
            if mean < bestValue - 1e-12 || (abs(mean - bestValue) <= 1e-12 && distance < bestDistance) {
                best = f
                bestValue = mean
                bestDistance = distance
            }
        }
        return lo + best * frame + frame / 2
    }

    // MARK: - Where the speech is

    /// The stretch of `range` that holds sound, as seconds from the start of `samples`, or nil if
    /// nothing in it stands out from the noise floor.
    ///
    /// Used for audio that Whisper returns as ONE untimed segment spanning the whole clip (anything
    /// 30 s or shorter): the segment would otherwise claim the leading and trailing silence as
    /// speech, which skews speaker attribution for short imports. Frames are 50 ms; "sound" is a
    /// frame above both an absolute floor and a fraction of the loudest frame, so a steady hiss does
    /// not read as speech, and the result is padded by `padSeconds`.
    public static func voicedSpan(
        in samples: [Float],
        range: Range<Int>,
        sampleRate: Int,
        padSeconds: TimeInterval = 0.15
    ) -> ClosedRange<TimeInterval>? {
        let frame = max(1, Int(0.05 * Double(sampleRate)))
        let lo = max(0, range.lowerBound)
        let hi = min(samples.count, range.upperBound)
        guard hi - lo >= frame else { return nil }
        let frameCount = (hi - lo) / frame
        var rms = [Double](repeating: 0, count: frameCount)
        samples.withUnsafeBufferPointer { buf in
            for f in 0..<frameCount {
                var sum = 0.0
                let base = lo + f * frame
                for i in base..<(base + frame) { sum += Double(buf[i]) * Double(buf[i]) }
                rms[f] = (sum / Double(frame)).squareRoot()
            }
        }
        guard let loudest = rms.max(), loudest > 0.002 else { return nil }
        let threshold = max(0.002, loudest * 0.08)
        guard let first = rms.firstIndex(where: { $0 >= threshold }),
              let last = rms.lastIndex(where: { $0 >= threshold }) else { return nil }
        let rate = Double(sampleRate)
        let start = max(0, Double(lo + first * frame) / rate - padSeconds)
        let end = min(Double(samples.count) / rate, Double(lo + (last + 1) * frame) / rate + padSeconds)
        return start...max(start, end)
    }

    // MARK: - Silence

    /// RMS below which a stretch counts as digital silence. About -80 dBFS: zero-filled padding and
    /// encoder tails, far below a quiet room's noise floor (-60 dBFS and up), so real but faint
    /// speech is never mistaken for it.
    public static let digitalSilenceRMS: Float = 1e-4

    /// Whether every sample of `range` is (effectively) digital silence.
    public static func isDigitalSilence(in samples: [Float], range: Range<Int>) -> Bool {
        let lo = max(0, range.lowerBound)
        let hi = min(samples.count, range.upperBound)
        guard hi > lo else { return true }
        var sum = 0.0
        samples.withUnsafeBufferPointer { buf in
            for i in lo..<hi { sum += Double(buf[i]) * Double(buf[i]) }
        }
        return Float((sum / Double(hi - lo)).squareRoot()) < digitalSilenceRMS
    }

    /// RMS a 50 ms frame must reach to count as possible speech: about -54 dBFS. Set low on purpose:
    /// skipping only saves time (Cohere was measured not to invent words over a quiet channel), so a
    /// faint mic must never be mistaken for silence.
    public static let quietFrameRMS: Double = 0.002

    /// Whether `range` holds less than `minVoicedSeconds` of frames loud enough to be speech. Used to
    /// skip decoding room tone, which an encoder-decoder model tends to fill with invented words.
    public static func isQuiet(
        in samples: [Float],
        range: Range<Int>,
        sampleRate: Int = 16_000,
        minVoicedSeconds: TimeInterval = 0.3
    ) -> Bool {
        let frame = max(1, Int(0.05 * Double(sampleRate)))
        let lo = max(0, range.lowerBound)
        let hi = min(samples.count, range.upperBound)
        guard hi - lo >= frame else { return true }
        let needed = max(1, Int((minVoicedSeconds / 0.05).rounded(.up)))
        var voiced = 0
        samples.withUnsafeBufferPointer { buf in
            var base = lo
            while base + frame <= hi {
                var sum = 0.0
                for i in base..<(base + frame) { sum += Double(buf[i]) * Double(buf[i]) }
                if (sum / Double(frame)).squareRoot() >= quietFrameRMS {
                    voiced += 1
                    if voiced >= needed { return }
                }
                base += frame
            }
        }
        return voiced < needed
    }
}
