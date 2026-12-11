import Foundation

/// Decides when the live transcript re-transcribes and when it locks text in, from the audio alone.
///
/// The model is not a streaming model; it is fast enough to re-run. So the live transcript keeps one
/// open *utterance* (audio since the last lock) and re-transcribes all of it on every pause, and
/// every `speakingInterval` of audio while the speaker keeps going. Each pass sees more context than
/// the last, so earlier words can change: "ocean" becomes "oceanography" once the rest arrives.
/// That revision is intended, and the UI shows the open utterance in a lighter style for it.
///
/// The utterance is locked (committed) and a new one started:
/// - at a long pause (`commitPause`) once it holds at least `minCommit` of audio, so finished
///   sentences stop moving; or
/// - when it reaches `cap`, at its latest short pause (or its quietest point when the speaker never
///   paused), so a pass never grows past what the model decodes in one chunk.
///
/// Pure and clocked by audio, not wall time: feed it 16 kHz mono samples as they arrive and ask
/// `next()` what to do. That makes it deterministic and unit-testable.
public struct LiveSegmenter: Sendable {

    public struct Config: Sendable {
        public var sampleRate = 16_000
        /// Trailing quiet that counts as a pause worth a fresh pass.
        public var pause: TimeInterval = 0.3
        /// Trailing quiet that locks the utterance, once it is at least `minCommit` long.
        public var commitPause: TimeInterval = 1.0
        public var minCommit: TimeInterval = 6
        /// Longest an utterance may grow before it is locked at a pause.
        public var cap: TimeInterval = 20
        /// While speech continues without a pause, re-transcribe after this much new audio.
        public var speakingInterval: TimeInterval = 0.6
        /// No pass until the utterance holds this much audio.
        public var minimumUtterance: TimeInterval = 0.4

        public init() {}
    }

    public enum Action: Equatable, Sendable {
        /// Re-transcribe the open utterance (sample range); the text replaces the provisional text.
        case transcribe(Range<Int>)
        /// Transcribe this range one last time and lock the text; the open utterance now starts at
        /// its upper bound.
        case commit(Range<Int>)
    }

    public static let frameSeconds: TimeInterval = 0.05

    public let config: Config
    private let frameSamples: Int
    /// RMS per 50 ms frame of everything ingested.
    public private(set) var levels: [Float] = []
    private var pending: [Float] = []
    private var utteranceStart = 0   // frame index
    private var lastPassEnd = 0      // frame index

    public init(config: Config = Config()) {
        self.config = config
        self.frameSamples = max(1, Int(Self.frameSeconds * Double(config.sampleRate)))
    }

    /// Samples ingested so far that fall in whole frames.
    public var sampleCount: Int { levels.count * frameSamples }

    /// Where the open utterance starts, in samples.
    public var utteranceStartSample: Int { utteranceStart * frameSamples }

    /// Append newly captured 16 kHz mono samples.
    public mutating func ingest(_ samples: [Float]) {
        pending.append(contentsOf: samples)
        var offset = 0
        while pending.count - offset >= frameSamples {
            var sum: Float = 0
            for i in offset..<(offset + frameSamples) { sum += pending[i] * pending[i] }
            levels.append((sum / Float(frameSamples)).squareRoot())
            offset += frameSamples
        }
        if offset > 0 { pending.removeFirst(offset) }
    }

    /// What to do now, or nil when nothing is worth a pass. Call until it returns nil: a commit can
    /// be followed by a pass over the new utterance.
    public mutating func next() -> Action? {
        let end = levels.count
        let length = end - utteranceStart
        guard seconds(length) >= config.minimumUtterance else { return nil }

        let threshold = speechThreshold()
        let voiced = levels[utteranceStart..<end].contains { $0 >= threshold }
        guard voiced else {
            // Nothing but room tone since the last lock: slide the start forward so the next
            // utterance does not drag seconds of silence into every pass.
            let keep = frames(0.2)
            if length > frames(1.0) { utteranceStart = end - keep; lastPassEnd = max(lastPassEnd, utteranceStart) }
            return nil
        }
        let trailingQuiet = Self.trailingCount(levels, from: utteranceStart, below: threshold)

        // Lock at a long pause.
        if seconds(trailingQuiet) >= config.commitPause, seconds(length - trailingQuiet) >= config.minCommit {
            let speechEnd = end - trailingQuiet
            let cut = min(end, speechEnd + frames(0.3))
            return commit(to: cut)
        }

        // Lock at the cap.
        if seconds(length) >= config.cap {
            let cut = capCut(threshold: threshold, end: end)
            return commit(to: cut)
        }

        // Re-transcribe on a fresh pause, or after enough new speech.
        let newFrames = end - lastPassEnd
        guard newFrames > 0 else { return nil }
        let pauseStart = end - trailingQuiet
        let freshPause = seconds(trailingQuiet) >= config.pause && lastPassEnd <= pauseStart
        if freshPause || seconds(newFrames) >= config.speakingInterval {
            lastPassEnd = end
            return .transcribe(sampleRange(utteranceStart, end))
        }
        return nil
    }

    // MARK: - Internals

    private mutating func commit(to cut: Int) -> Action {
        let range = sampleRange(utteranceStart, cut)
        utteranceStart = cut
        lastPassEnd = cut
        return .commit(range)
    }

    /// Where to cut an utterance that hit the cap: the middle of its latest pause at least 5 s in,
    /// else the quietest frame of its last 5 s.
    private func capCut(threshold: Float, end: Int) -> Int {
        let earliest = utteranceStart + frames(5)
        let pauseFrames = frames(config.pause)
        var run = 0
        var index = end - 1
        while index >= earliest {
            if levels[index] < threshold {
                run += 1
            } else {
                if run >= pauseFrames { return index + 1 + run / 2 }
                run = 0
            }
            index -= 1
        }
        let from = max(earliest, end - frames(5))
        guard from < end else { return end }
        var best = from
        for i in from..<end where levels[i] < levels[best] { best = i }
        return best + 1
    }

    /// RMS a frame must reach to count as speech: a quarter of the way from the noise floor (20th
    /// percentile of everything heard) to the speech level (95th), never below about -54 dBFS.
    func speechThreshold() -> Float {
        let floorRMS: Float = 0.002
        guard levels.count >= 10 else { return max(floorRMS, 0.006) }
        let sorted = levels.sorted()
        let noise = sorted[sorted.count / 5]
        let speech = sorted[min(sorted.count - 1, sorted.count * 95 / 100)]
        return max(floorRMS, noise + 0.25 * (speech - noise))
    }

    static func trailingCount(_ levels: [Float], from start: Int, below threshold: Float) -> Int {
        var count = 0
        var i = levels.count - 1
        while i >= start, levels[i] < threshold { count += 1; i -= 1 }
        return count
    }

    private func frames(_ seconds: TimeInterval) -> Int { Int((seconds / Self.frameSeconds).rounded()) }
    private func seconds(_ frames: Int) -> TimeInterval { Double(frames) * Self.frameSeconds }
    private func sampleRange(_ from: Int, _ to: Int) -> Range<Int> { (from * frameSamples)..<(to * frameSamples) }
}
