import Foundation
import BetterVoiceCore

/// Watches a live meeting recording for the silence that means he forgot to press stop, and asks.
///
/// One instance per recording, created by `MeetingCoordinator.startMeeting()` and torn down by
/// every path that ends the recording. Owns:
/// - two `VoiceFeed`s the capturers push audio into (`systemFeed`, `micFeed`);
/// - a background task that, four times a second, runs the voice-activity detector over whatever
///   audio has arrived and hands the verdicts to the pure `MeetingSilenceMonitor` (Core) on the
///   main actor;
/// - the prompt card and notification the monitor's events turn into.
///
/// The recording never depends on any of this: if the VAD model is missing, still downloading, or
/// fails, the feeds fill and drop their oldest audio, no verdicts reach the monitor, and no prompt
/// is shown. Capture, the WAV files and the HUD are not touched.
///
/// It never stops the recording by itself. `onStopRequested` is called only from the card's
/// "Stop Recording" button.
@MainActor
final class MeetingSilenceWatcher {

    private let analyzer = VoiceActivityAnalyzer()
    private var monitor: MeetingSilenceMonitor
    private let prompt = MeetingSilencePrompt()
    private let onStopRequested: () -> Void
    private let epoch = ContinuousClock.now
    private var worker: Task<Void, Never>?
    private var stopped = false

    /// How often queued audio is analysed. A VAD hop is 256 ms, so this adds at most ~250 ms.
    private static let tick: Duration = .milliseconds(250)

    /// Capture-callback endpoints. `nonisolated`: capturers call these on their own queues.
    nonisolated var systemFeed: VoiceFeed { analyzer.systemFeed }
    nonisolated var micFeed: VoiceFeed { analyzer.micFeed }

    /// - Parameter onStopRequested: runs on the main actor when the user taps "Stop Recording".
    ///   It should do exactly what a manual stop does.
    init(config: MeetingSilenceConfig = .default, onStopRequested: @escaping () -> Void) {
        self.monitor = MeetingSilenceMonitor(config: config)
        self.onStopRequested = onStopRequested
    }

    /// Whether the user setting allows asking. Read once per tick so flipping it mid-recording
    /// takes effect within a quarter of a second.
    private var isEnabled: Bool {
        RuntimeConfig.shared.askToStopOnSilenceEnabled
    }

    func start() {
        guard worker == nil, !stopped else { return }
        let analyzer = self.analyzer
        worker = Task.detached(priority: .utility) { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: MeetingSilenceWatcher.tick)
                if Task.isCancelled { break }

                if !analyzer.isReady {
                    // Kicks off the (possibly downloading) load in the background, returns at once.
                    if let manager = await VoiceActivityModel.shared.readyManager() { analyzer.setDetector(manager) }
                    // Until it is ready there is nothing to analyse; the monitor just sees time pass.
                }
                let now = await MainActor.run { self?.seconds() }
                guard let now else { break }
                let observations = await analyzer.analyze(now: now)
                guard await MainActor.run(body: { self?.apply(observations, now: now) != nil }) else { break }
            }
        }
    }

    /// Ends watching: stops the feeds (late capture callbacks become no-ops), cancels the worker,
    /// takes down the card and the notification. Idempotent; safe from any recording-end path.
    func stop() {
        guard !stopped else { return }
        stopped = true
        analyzer.stop()
        worker?.cancel()
        worker = nil
        dismissUI()
    }

    // MARK: - Monitor plumbing (main actor)

    private func seconds() -> TimeInterval {
        let d = ContinuousClock.now - epoch
        return Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18
    }

    /// Feeds one tick's verdicts to the monitor. Returns nil once stopped so the worker can exit.
    private func apply(_ observations: [VoiceActivityAnalyzer.Observation], now: TimeInterval) -> Void? {
        guard !stopped else { return nil }
        guard isEnabled else {
            // Turned off mid-recording: take any question down and stay quiet. When it is turned
            // back on, the time spent off looks like a detector stall to the monitor (it hears no
            // observations meanwhile), so the countdown restarts rather than prompting at once.
            if prompt.isShowing { monitor.userChoseKeepRecording(); dismissUI() }
            return ()
        }
        var events: [MeetingSilenceMonitor.Event] = []
        for o in observations {
            if let e = monitor.observe(track: o.track, at: o.time, voice: o.voice) { events.append(e) }
        }
        if let e = monitor.advance(to: now) { events.append(e) }
        for event in events { handle(event) }
        return ()
    }

    private func handle(_ event: MeetingSilenceMonitor.Event) {
        switch event {
        case .promptNow(let silentFor):
            Logger.log("Meeting", "No voice on either track for \(Int(silentFor))s — asking whether to stop")
            prompt.show(
                silentFor: silentFor,
                onStop: { [weak self] in
                    Logger.log("Meeting", "Silence prompt: user chose Stop Recording")
                    MeetingSilenceNotification.clear()
                    self?.onStopRequested()
                },
                onKeep: { [weak self] in
                    Logger.log("Meeting", "Silence prompt: user chose Keep Recording")
                    self?.monitor.userChoseKeepRecording()
                    MeetingSilenceNotification.clear()
                }
            )
            MeetingSilenceNotification.post(silentFor: silentFor)
        case .dismissPrompt:
            Logger.log("Meeting", "Voice resumed — silence prompt dismissed")
            dismissUI()
        }
    }

    private func dismissUI() {
        prompt.hide()
        MeetingSilenceNotification.clear()
    }
}
