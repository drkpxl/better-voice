import Foundation

/// Tunables for `MeetingSilenceMonitor`. Every threshold is a named constant so the owner can change
/// one number without reading the state machine.
public struct MeetingSilenceConfig: Equatable, Sendable {

    /// How long nobody may speak, once someone HAS spoken since the recording started, before the
    /// user is asked whether to stop. The owner's number: "if it doesn't hear any voices for 30
    /// seconds, it will ask".
    public static let defaultSilenceTimeout: TimeInterval = 30

    /// Longer allowance while NOBODY has spoken yet. Without it the prompt would fire at second 30
    /// of every recording started a minute before the meeting does (waiting room, someone fetching
    /// coffee), which is nagging, not catching a forgotten stop. Two minutes is a guess at "a
    /// meeting that is late but not abandoned"; it is the number most worth revisiting.
    public static let defaultInitialGrace: TimeInterval = 120

    /// Voice has to persist this long, on one track, before it counts. A VAD frame is ~256 ms, so
    /// this is three consecutive frames: a cough, a mouse click or one spurious frame is not a
    /// conversation and must not restart the 30 s countdown.
    public static let defaultMinVoiceRun: TimeInterval = 0.5

    /// Non-voice time inside a voice run that does NOT end the run. Natural speech has gaps between
    /// words; without this a run would break on every pause and a person talking could fail to ever
    /// reach `minVoiceRun`. One 256 ms frame of doubt is forgiven, two are not.
    public static let defaultRunGapTolerance: TimeInterval = 0.3

    /// Longest stretch with no observation from ANY track before the detector is treated as stalled
    /// (model still loading, worker starved, both capturers delivering nothing). Silence is only
    /// counted across time that was actually observed, so a stall restarts the countdown instead
    /// of being mistaken for quiet.
    public static let defaultMaxObservationGap: TimeInterval = 3

    public var silenceTimeout: TimeInterval
    public var initialGrace: TimeInterval
    public var minVoiceRun: TimeInterval
    public var runGapTolerance: TimeInterval
    public var maxObservationGap: TimeInterval

    public init(
        silenceTimeout: TimeInterval = MeetingSilenceConfig.defaultSilenceTimeout,
        initialGrace: TimeInterval = MeetingSilenceConfig.defaultInitialGrace,
        minVoiceRun: TimeInterval = MeetingSilenceConfig.defaultMinVoiceRun,
        runGapTolerance: TimeInterval = MeetingSilenceConfig.defaultRunGapTolerance,
        maxObservationGap: TimeInterval = MeetingSilenceConfig.defaultMaxObservationGap
    ) {
        self.silenceTimeout = silenceTimeout
        self.initialGrace = initialGrace
        self.minVoiceRun = minVoiceRun
        self.runGapTolerance = runGapTolerance
        self.maxObservationGap = maxObservationGap
    }

    public static let `default` = MeetingSilenceConfig()
}

/// Decides when a live meeting recording has gone quiet long enough to ask "stop recording?".
///
/// Pure and deterministic: it owns no clock, no timer and no detector. The caller feeds it
/// `observe(track:at:voice:)` for each voice-activity verdict on either captured track and calls
/// `advance(to:)` on a timer; it answers with at most one `Event` per call. All times are seconds
/// on any monotonic timeline the caller likes (it only ever subtracts them).
///
/// Rules, in the order they bite:
/// - **Voice means speech on EITHER track**, but a voice verdict only counts once it has lasted
///   `minVoiceRun` on that one track (see `MeetingSilenceConfig`). Frames from different tracks are
///   never stitched into one run.
/// - **Silence is only counted across observed time.** Time before the first observation, and any
///   stretch longer than `maxObservationGap` with no observation at all, is unknown rather than
///   quiet: the countdown restarts when observations resume. Nothing prompts while the detector
///   is stalled or has not produced anything yet (for instance a VAD model still downloading).
/// - **`silenceTimeout` after speech, `initialGrace` before any.** "Speech" here means confirmed
///   voice since this monitor was created, not since the last prompt.
/// - **Voice while the prompt is showing dismisses it and re-arms.** The countdown then starts
///   afresh from that voice.
/// - **After "Keep Recording" it stays quiet until voice is heard again**, and only then can a
///   fresh `silenceTimeout` of silence prompt again.
/// - **It never stops anything.** An unanswered prompt stays up (or simply stays "asked") for as
///   long as the recording runs.
public struct MeetingSilenceMonitor: Sendable {

    public enum Track: Hashable, Sendable {
        /// The Mac's system audio output: the other people on the call.
        case system
        /// The user's own microphone: best-effort, may never report at all.
        case mic
    }

    public enum Event: Equatable, Sendable {
        /// Show the question. `silentFor` is the threshold that was just reached (30 s normally,
        /// the longer grace before anyone has spoken), for wording the prompt.
        case promptNow(silentFor: TimeInterval)
        /// Voice came back while the prompt was up: take it down.
        case dismissPrompt
    }

    public let config: MeetingSilenceConfig

    /// True from `.promptNow` until voice resumes or the user answers.
    public private(set) var isPromptShowing = false
    /// True once voice has been confirmed on either track since the monitor was created.
    public private(set) var hasHeardVoice = false

    /// "Keep Recording" was chosen and no voice has been heard since.
    private var suppressedUntilVoice = false
    /// The instant the current silence is measured from: the last confirmed voice, or the start of
    /// observation / the end of the last stall.
    private var silenceAnchor: TimeInterval?
    private var lastObservation: TimeInterval?

    private struct RunState {
        var runStart: TimeInterval?
        var lastVoice: TimeInterval?
    }
    private var runs: [Track: RunState] = [:]

    public init(config: MeetingSilenceConfig = .default) {
        self.config = config
    }

    // MARK: - Input

    /// One voice-activity verdict about a track, stamped with the time its audio ended.
    /// Observations may arrive from both tracks interleaved; a timestamp earlier than one already
    /// seen is clamped forward rather than trusted.
    public mutating func observe(track: Track, at rawTime: TimeInterval, voice: Bool) -> Event? {
        let time = max(rawTime, lastObservation ?? rawTime)

        // First observation, or the detector went away for a while: silence before this moment
        // is unknown, so measure from here.
        if let last = lastObservation, time - last > config.maxObservationGap {
            silenceAnchor = time
            runs = [:]
        } else if lastObservation == nil {
            silenceAnchor = time
        }
        lastObservation = time

        var state = runs[track] ?? RunState()
        var confirmed = false
        if voice {
            if let lastVoice = state.lastVoice, time - lastVoice <= config.runGapTolerance, state.runStart != nil {
                // Continuing the run.
            } else {
                state.runStart = time
            }
            state.lastVoice = time
            if let start = state.runStart, time - start >= config.minVoiceRun {
                confirmed = true
            }
        } else if let lastVoice = state.lastVoice, time - lastVoice > config.runGapTolerance {
            state.runStart = nil
        }
        runs[track] = state

        if confirmed {
            hasHeardVoice = true
            silenceAnchor = time
            suppressedUntilVoice = false
            if isPromptShowing {
                isPromptShowing = false
                return .dismissPrompt
            }
            return nil
        }
        return evaluate(now: time)
    }

    /// Timer tick. Needed because a detector that stops reporting also stops calling `observe`, and
    /// because silence is a duration, not an event.
    public mutating func advance(to now: TimeInterval) -> Event? {
        evaluate(now: now)
    }

    /// The user answered "Keep Recording". No further prompt until voice is confirmed again.
    public mutating func userChoseKeepRecording() {
        isPromptShowing = false
        suppressedUntilVoice = true
    }

    // MARK: - Decision

    /// Seconds of silence the current state allows before prompting.
    public var currentLimit: TimeInterval {
        hasHeardVoice ? config.silenceTimeout : config.initialGrace
    }

    private mutating func evaluate(now: TimeInterval) -> Event? {
        guard !isPromptShowing, !suppressedUntilVoice,
              let anchor = silenceAnchor, let last = lastObservation else { return nil }
        // Stalled: no verdict is fresh, so nothing can be said about the last few seconds.
        guard now - last <= config.maxObservationGap else { return nil }
        let limit = currentLimit
        guard now - anchor >= limit else { return nil }
        isPromptShowing = true
        return .promptNow(silentFor: limit)
    }
}
