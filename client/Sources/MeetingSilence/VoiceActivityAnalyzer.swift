import Foundation
import CoreML
import FluidAudio
import BetterVoiceCore

/// Loads (downloading on first use) the Silero voice-activity model, once per process, and never
/// on the recording's critical path.
///
/// `MeetingSilenceWatcher` asks for it from a background task and carries on without it: until it
/// reports ready there is no detector, so there are no observations, so the monitor cannot prompt.
/// A failed load (offline on the first ever recording, say) is retried later and costs nothing
/// else; the recording itself never learns about it.
actor VoiceActivityModel {

    static let shared = VoiceActivityModel()

    private var manager: VadManager?
    private var loading: Task<VadManager?, Never>?
    private var lastFailure: ContinuousClock.Instant?

    /// Seconds to wait before trying a failed download again.
    private static let retryInterval: Duration = .seconds(60)

    /// The loaded detector, or nil if it is not ready (yet). Starts a load in the background if
    /// none is running and the last failure is old enough; returns immediately either way.
    func readyManager(baseDirectory: URL? = nil) -> VadManager? {
        if let manager { return manager }
        if loading == nil {
            if let lastFailure, ContinuousClock.now - lastFailure < Self.retryInterval { return nil }
            loading = Task.detached(priority: .utility) { [weak self] in
                let result = await Self.load(baseDirectory: baseDirectory)
                await self?.finishLoading(result)
                return result
            }
        }
        return nil
    }

    /// Await the load to completion. For the benchmark only; the app never waits on it.
    func loadAndWait(baseDirectory: URL? = nil, computeUnits: MLComputeUnitsChoice = .cpuOnly) async -> VadManager? {
        if let manager { return manager }
        let result = await Self.load(baseDirectory: baseDirectory, computeUnits: computeUnits)
        finishLoading(result)
        return result
    }

    private func finishLoading(_ result: VadManager?) {
        loading = nil
        if let result { manager = result; lastFailure = nil } else { lastFailure = .now }
    }

    /// CPU only, by default and in the app: measured at ~0.16% of one core against ~0.23% with the
    /// Neural Engine allowed (`--bench-silence`), so there is nothing to gain from waking the ANE
    /// for a model this small, and it stays out of the way of anything else that wants it.
    enum MLComputeUnitsChoice { case cpuOnly, cpuAndNeuralEngine }

    private static func load(baseDirectory: URL?, computeUnits: MLComputeUnitsChoice = .cpuOnly) async -> VadManager? {
        let started = Date()
        do {
            let config: VadConfig
            switch computeUnits {
            case .cpuAndNeuralEngine: config = VadConfig()
            case .cpuOnly: config = VadConfig(computeUnits: .cpuOnly)
            }
            let manager = try await VadManager(config: config, modelDirectory: baseDirectory ?? defaultBaseDirectory())
            Logger.log("Meeting", "Voice-activity model ready in \(String(format: "%.1f", Date().timeIntervalSince(started)))s")
            return manager
        } catch {
            Logger.log("Meeting", "Voice-activity model unavailable (\(error)) — silence prompt stays off for now")
            return nil
        }
    }

    /// `…/Application Support/FluidAudio` for release builds, `FluidAudio-Dev` for dev builds: the
    /// same per-channel split `ParakeetModelDownloader` makes for the ASR models, for the same
    /// reason (a dev run must not be able to disturb the release install's cache).
    static func defaultBaseDirectory() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let isDev = Bundle.main.bundleIdentifier?.hasSuffix(".dev") ?? false
        return appSupport.appendingPathComponent(isDev ? "FluidAudio-Dev" : "FluidAudio", isDirectory: true)
    }
}

/// Turns the two tracks' 16 kHz sample streams into timestamped voice / no-voice verdicts.
///
/// `analyze(now:)` is the ONE code path that runs the detector, used by the app's watcher (with a
/// real clock) and by `--bench-silence` (with a synthetic one), so what the bench measures is what
/// ships. Called from a single task at a time; not for capture queues.
final class VoiceActivityAnalyzer: @unchecked Sendable {

    /// Silero probability at or above which a 256 ms frame is called voice. FluidAudio's own
    /// default is 0.85, tuned for cutting clips; here a frame only has to be believable because
    /// `MeetingSilenceMonitor` demands a sustained run before anything counts.
    static let voiceProbabilityThreshold: Float = 0.5

    struct Observation: Sendable {
        let track: MeetingSilenceMonitor.Track
        /// Seconds on the caller's timeline at which this frame's audio ended.
        let time: TimeInterval
        let probability: Float
        var voice: Bool { probability >= VoiceActivityAnalyzer.voiceProbabilityThreshold }
    }

    let systemFeed = VoiceFeed()
    let micFeed = VoiceFeed()

    private var vad: VadManager?
    private var states: [MeetingSilenceMonitor.Track: VadStreamState] = [:]
    private let chunk = UnsafeMutablePointer<Float>.allocate(capacity: VadChunk.samples)

    /// Cumulative seconds spent inside the model, for the bench.
    private(set) var inferenceSeconds: Double = 0
    private(set) var chunksProcessed = 0

    init() { chunk.initialize(repeating: 0, count: VadChunk.samples) }
    deinit { chunk.deallocate() }

    var isReady: Bool { vad != nil }

    /// Hands over the loaded detector. Anything captured before this moment is dropped: stamping
    /// stale audio as "now" would tell the monitor about speech that happened earlier.
    func setDetector(_ manager: VadManager) {
        vad = manager
        systemFeed.discardPending()
        micFeed.discardPending()
        states = [:]
    }

    func stop() {
        systemFeed.stop()
        micFeed.stop()
    }

    /// Runs the detector over every whole 256 ms chunk waiting on either track. Chunks are stamped
    /// backwards from `now` at 256 ms spacing, i.e. as if the newest just ended.
    func analyze(now: TimeInterval) async -> [Observation] {
        guard let vad else { return [] }
        var observations: [Observation] = []
        for (track, feed) in [(MeetingSilenceMonitor.Track.system, systemFeed), (.mic, micFeed)] {
            let pending = feed.pendingChunks
            guard pending > 0 else { continue }
            var state = states[track] ?? VadStreamState.initial()
            for index in 0..<pending {
                guard feed.drainChunk(into: chunk) else { break }
                let samples = Array(UnsafeBufferPointer(start: chunk, count: VadChunk.samples))
                let began = DispatchTime.now().uptimeNanoseconds
                do {
                    let result = try await vad.processStreamingChunk(samples, state: state)
                    state = result.state
                    let time = now - Double(pending - 1 - index) * VadChunk.seconds
                    observations.append(Observation(track: track, time: time, probability: result.probability))
                } catch {
                    Logger.log("Meeting", "Voice-activity inference failed (\(error)); dropping frame")
                }
                inferenceSeconds += Double(DispatchTime.now().uptimeNanoseconds - began) / 1e9
                chunksProcessed += 1
            }
            states[track] = state
        }
        return observations
    }
}
