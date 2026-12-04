import Foundation

/// Streaming downmix + downsample to 16 kHz mono Float, for feeding a voice-activity detector
/// from a capture callback.
///
/// Built for being called on a realtime-adjacent audio queue: `process` allocates nothing, takes
/// no lock and calls nothing it does not own. Its only storage is a few scalars, so a caller can
/// create one off-thread and then only ever touch it from one capture queue.
///
/// Method: AREA AVERAGING. Each output sample is the mean of the (fractionally weighted) input
/// samples its 1/16000 s slot covers. For the usual 48 kHz and 44.1 kHz inputs that is a box
/// low-pass followed by decimation: cheap, and good enough for a detector that only wants the
/// 100 Hz - 4 kHz speech band (the harness in `Bench/SilenceBenchmark.swift` compares the verdicts
/// against an `AVAudioConverter` reference). Inputs at or below 16 kHz degenerate to sample-and-
/// hold, which is fine for the same reason. Channels are averaged, not picked: a mic that puts its
/// signal on one channel of two halves in level rather than vanishing.
public struct VoiceFeedResampler: Sendable {

    public static let outputSampleRate: Double = 16_000

    private var inputRate: Double = 0
    /// Input samples per output sample.
    private var step: Double = 0
    /// Fraction of the current output slot already consumed, in input samples [0, step).
    private var filled: Double = 0
    private var accumulator: Double = 0

    public init() {}

    /// Forget partial state (stream restarted, or the format changed).
    public mutating func reset() {
        filled = 0
        accumulator = 0
    }

    /// Converts `frames` input frames to 16 kHz mono and writes at most `outputCapacity` samples.
    ///
    /// - Parameters:
    ///   - sampleAt: returns the mono (channel-averaged) sample for a frame index. Passed as a
    ///     closure so Float32/Int16/planar/interleaved all share this loop without copying.
    /// - Returns: number of samples written. If `outputCapacity` is too small the REST OF THE
    ///   INPUT IS DROPPED for this call (size it for `maxOutputCount`); a detector missing a few
    ///   milliseconds is harmless, an allocation here is not.
    @discardableResult
    public mutating func process(
        frames: Int,
        sampleRate: Double,
        output: UnsafeMutablePointer<Float>,
        outputCapacity: Int,
        sampleAt: (Int) -> Float
    ) -> Int {
        guard frames > 0, sampleRate > 0, outputCapacity > 0 else { return 0 }
        if sampleRate != inputRate {
            inputRate = sampleRate
            step = sampleRate / Self.outputSampleRate
            reset()
        }

        var written = 0
        var index = 0
        while index < frames {
            let sample = Double(sampleAt(index))
            index += 1
            if step <= 1 {
                // Upsampling or equal rate: emit `1/step` copies per input sample.
                filled += 1
                while filled >= step {
                    guard written < outputCapacity else { return written }
                    output[written] = Float(sample)
                    written += 1
                    filled -= step
                }
                continue
            }
            // Decimating: this input sample contributes to the current slot, and possibly spills
            // into the next.
            var remaining = 1.0
            while remaining > 0 {
                let room = step - filled
                if remaining < room {
                    accumulator += sample * remaining
                    filled += remaining
                    remaining = 0
                } else {
                    accumulator += sample * room
                    remaining -= room
                    guard written < outputCapacity else { reset(); return written }
                    output[written] = Float(accumulator / step)
                    written += 1
                    accumulator = 0
                    filled = 0
                }
            }
        }
        return written
    }

    /// Upper bound on the samples `process` can emit for `frames` input frames at `sampleRate`.
    public static func maxOutputCount(frames: Int, sampleRate: Double) -> Int {
        guard sampleRate > 0 else { return 0 }
        return Int((Double(frames) * outputSampleRate / sampleRate).rounded(.up)) + 2
    }
}

/// Fixed-capacity FIFO of mono 16 kHz samples that DROPS THE OLDEST when full. Preallocated at
/// init; `append` and `drain` never allocate. Not thread-safe by itself: the app wraps it in a
/// lock whose critical sections are a single memcpy.
public struct VoiceSampleRing: Sendable {
    private var storage: [Float]
    private var head = 0          // index of the oldest sample
    private var count = 0
    /// Samples discarded because the consumer fell behind. A diagnostic, not an error.
    public private(set) var droppedSamples = 0

    public var capacity: Int { storage.count }
    public var availableCount: Int { count }

    public init(capacity: Int) {
        storage = [Float](repeating: 0, count: max(capacity, 1))
    }

    public mutating func append(_ samples: UnsafeBufferPointer<Float>) {
        guard let base = samples.baseAddress, samples.count > 0 else { return }
        var source = base
        var n = samples.count
        let cap = storage.count
        if n > cap {                       // keep only the newest `cap`
            droppedSamples += n - cap
            source += n - cap
            n = cap
        }
        let overflow = count + n - cap
        if overflow > 0 {
            droppedSamples += overflow
            head = (head + overflow) % cap
            count -= overflow
        }
        var tail = (head + count) % cap
        storage.withUnsafeMutableBufferPointer { dst in
            var remaining = n
            while remaining > 0 {
                let run = min(remaining, cap - tail)
                (dst.baseAddress! + tail).update(from: source, count: run)
                source += run
                tail = (tail + run) % cap
                remaining -= run
            }
        }
        count += n
    }

    /// Moves exactly `n` oldest samples into `destination`; returns false (and moves nothing) if
    /// fewer than `n` are available.
    public mutating func drain(_ n: Int, into destination: UnsafeMutablePointer<Float>) -> Bool {
        guard n <= count else { return false }
        let cap = storage.count
        storage.withUnsafeBufferPointer { src in
            var remaining = n
            var out = destination
            var from = head
            while remaining > 0 {
                let run = min(remaining, cap - from)
                out.update(from: src.baseAddress! + from, count: run)
                out += run
                from = (from + run) % cap
                remaining -= run
            }
        }
        head = (head + n) % cap
        count -= n
        return true
    }

    public mutating func removeAll() {
        head = 0
        count = 0
    }
}
