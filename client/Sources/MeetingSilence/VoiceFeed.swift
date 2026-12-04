@preconcurrency import AVFoundation
import Synchronization
import BetterVoiceCore

/// One captured track's tap into the voice-activity detector.
///
/// `push(_:)` is called FROM THE CAPTURE CALLBACK (the system tap's IO queue, the mic's capture
/// queue), so it is built to be unable to hurt capture:
/// - **No allocation.** The scratch buffer and the ring are allocated once in `init`; the resampler
///   is a handful of scalars.
/// - **No blocking.** The only shared state is the ring, taken with `withLockIfAvailable`: if the
///   analysis side happens to be copying out of it at that instant, this slice of audio is simply
///   not shown to the detector (a few milliseconds missing from a detector's view; the WAV is
///   written by a different call and is untouched).
/// - **No work worth measuring.** Averaging channels and decimating to 16 kHz is a few
///   multiply-adds per input sample (see the CPU numbers from `--bench-silence`).
/// - **No callbacks out.** Nothing here calls into the UI, the detector, the logger or the
///   coordinator.
///
/// The analysis side calls `drain` from its own task, never from a capture queue.
final class VoiceFeed: @unchecked Sendable {

    /// Largest block the scratch holds in one go; longer input buffers are processed in slices.
    private static let scratchCapacity = 4096
    /// How much unconsumed audio the ring keeps (8 VAD chunks = 2 s). A detector that falls
    /// further behind than that loses the oldest audio rather than growing memory or latency.
    static let ringCapacity = VadChunk.samples * 8

    private struct Shared {
        var ring = VoiceSampleRing(capacity: VoiceFeed.ringCapacity)
        var accepting = true
    }
    private let shared = Mutex(Shared())

    // Producer-queue-only state: touched by `push` alone, from one serial capture queue.
    private var resampler = VoiceFeedResampler()
    private let scratch: UnsafeMutablePointer<Float>
    /// Slices skipped because the lock was busy. Written by the producer only; read for diagnostics.
    private let skippedSlices = Atomic<Int>(0)
    /// Total raw samples handed to the ring, for the bench's accounting.
    private let producedSamples = Atomic<Int>(0)

    init() {
        scratch = UnsafeMutablePointer<Float>.allocate(capacity: Self.scratchCapacity)
        scratch.initialize(repeating: 0, count: Self.scratchCapacity)
    }

    deinit { scratch.deallocate() }

    /// Capture-callback entry point. Safe to call from any one serial queue at a time.
    func push(_ buffer: AVAudioPCMBuffer) {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return }
        let format = buffer.format
        let rate = format.sampleRate
        let channels = Int(format.channelCount)
        guard rate > 0, channels > 0 else { return }
        let stride = buffer.stride
        let interleaved = format.isInterleaved

        // Frames per slice such that the output always fits the scratch.
        let slice = max(1, Int(Double(Self.scratchCapacity - 4) * rate / VoiceFeedResampler.outputSampleRate))

        if let data = buffer.floatChannelData {
            let invChannels = 1 / Float(channels)
            feed(frames: frames, rate: rate, slice: slice) { index in
                var sum: Float = 0
                if interleaved {
                    let base = index * stride
                    for c in 0..<channels { sum += data[0][base + c] }
                } else {
                    for c in 0..<channels { sum += data[c][index] }
                }
                return sum * invChannels
            }
        } else if let data = buffer.int16ChannelData {
            let scale = 1 / (Float(channels) * 32768)
            feed(frames: frames, rate: rate, slice: slice) { index in
                var sum: Float = 0
                if interleaved {
                    let base = index * stride
                    for c in 0..<channels { sum += Float(data[0][base + c]) }
                } else {
                    for c in 0..<channels { sum += Float(data[c][index]) }
                }
                return sum * scale
            }
        } else if let data = buffer.int32ChannelData {
            let scale = 1 / (Float(channels) * 2_147_483_648)
            feed(frames: frames, rate: rate, slice: slice) { index in
                var sum: Float = 0
                if interleaved {
                    let base = index * stride
                    for c in 0..<channels { sum += Float(data[0][base + c]) }
                } else {
                    for c in 0..<channels { sum += Float(data[c][index]) }
                }
                return sum * scale
            }
        }
    }

    private func feed(frames: Int, rate: Double, slice: Int, sampleAt: (Int) -> Float) {
        var start = 0
        while start < frames {
            let n = min(slice, frames - start)
            let first = start
            let written = resampler.process(
                frames: n, sampleRate: rate, output: scratch, outputCapacity: Self.scratchCapacity
            ) { sampleAt(first + $0) }
            if written > 0 {
                let out = UnsafeBufferPointer(start: scratch, count: written)
                let appended: Void? = shared.withLockIfAvailable { state in
                    if state.accepting { state.ring.append(out) }
                }
                if appended == nil { skippedSlices.add(1, ordering: .relaxed) }
                producedSamples.add(written, ordering: .relaxed)
            }
            start += n
        }
    }

    // MARK: - Analysis side

    /// Moves one `VadChunk.samples`-long block into `destination` if a whole one is waiting.
    func drainChunk(into destination: UnsafeMutablePointer<Float>) -> Bool {
        shared.withLock { $0.ring.drain(VadChunk.samples, into: destination) }
    }

    /// Whole chunks currently waiting.
    var pendingChunks: Int {
        shared.withLock { $0.ring.availableCount } / VadChunk.samples
    }

    /// Discard anything waiting (used when the detector becomes ready: audio from before that is
    /// stale and must not be stamped as "now").
    func discardPending() {
        shared.withLock { $0.ring.removeAll() }
    }

    /// Stop accepting audio. Called when the recording stops, before the capturers are torn down;
    /// any `push` still in flight finds the flag cleared and does nothing.
    func stop() {
        shared.withLock { state in
            state.accepting = false
            state.ring.removeAll()
        }
    }

    /// `(skipped slices, droppedSamples)` for diagnostics and the bench.
    var diagnostics: (skippedSlices: Int, droppedSamples: Int, producedSamples: Int) {
        (skippedSlices.load(ordering: .relaxed), shared.withLock { $0.ring.droppedSamples }, producedSamples.load(ordering: .relaxed))
    }
}

/// The VAD model's fixed hop: 4096 samples of 16 kHz audio (256 ms). Mirrors
/// `FluidAudio.VadManager.chunkSize` without making the feed depend on the model.
enum VadChunk {
    static let samples = 4096
    static let seconds = Double(samples) / VoiceFeedResampler.outputSampleRate
}
