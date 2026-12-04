import XCTest
@testable import BetterVoiceCore

/// Contract for `MeetingSilenceMonitor`: when a live recording may ask "stop?", and when it must not.
/// Everything runs on a synthetic clock, so these are exact, not timing-dependent.
final class MeetingSilenceMonitorTests: XCTestCase {

    private let frame: TimeInterval = 0.256   // one Silero VAD hop

    /// Drives a monitor with a scripted timeline and records every event with its time.
    private struct Rig {
        var monitor: MeetingSilenceMonitor
        var now: TimeInterval = 0
        var events: [(time: TimeInterval, event: MeetingSilenceMonitor.Event)] = []

        init(config: MeetingSilenceConfig = .default) { monitor = MeetingSilenceMonitor(config: config) }

        /// `seconds` of observations on the given tracks, each reporting `voice` (nil = the track
        /// reports nothing at all), then a timer tick per frame.
        mutating func run(_ seconds: TimeInterval, system: Bool? = false, mic: Bool? = false, frame: TimeInterval = 0.256) {
            let end = now + seconds
            while now + 1e-9 < end {
                now += frame
                if let system { record(monitor.observe(track: .system, at: now, voice: system)) }
                if let mic { record(monitor.observe(track: .mic, at: now, voice: mic)) }
                record(monitor.advance(to: now))
            }
        }

        mutating func record(_ event: MeetingSilenceMonitor.Event?) {
            if let event { events.append((now, event)) }
        }

        var prompts: [TimeInterval] { events.compactMap { if case .promptNow = $0.event { return $0.time } else { return nil } } }
        var dismissals: [TimeInterval] { events.compactMap { $0.event == .dismissPrompt ? $0.time : nil } }
    }

    // MARK: - Basic timing

    func test_promptsAfterThirtySecondsOfSilenceOnceVoiceWasHeard() {
        var rig = Rig()
        rig.run(5, system: true)             // someone talks for 5 s
        let voiceEnd = rig.now
        rig.run(40, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
        // 30 s after the last confirmed voice (to within a frame).
        XCTAssertEqual(rig.prompts[0] - voiceEnd, 30, accuracy: rig.monitor.config.silenceTimeout * 0.02)
        XCTAssertEqual(rig.events.first?.event, .promptNow(silentFor: 30))
        XCTAssertTrue(rig.monitor.isPromptShowing)
    }

    func test_noPromptBeforeThirtySeconds() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(29, system: false)
        XCTAssertTrue(rig.prompts.isEmpty)
    }

    func test_defaultsAreTheDocumentedNumbers() {
        XCTAssertEqual(MeetingSilenceConfig.default.silenceTimeout, 30)
        XCTAssertEqual(MeetingSilenceConfig.default.initialGrace, 120)
    }

    // MARK: - Initial grace

    func test_neverHeardVoiceUsesTheLongerGrace() {
        var rig = Rig()
        rig.run(100, system: false, mic: false)
        XCTAssertTrue(rig.prompts.isEmpty, "second 30 of a recording that has not started yet must not nag")
        rig.run(30, system: false, mic: false)
        XCTAssertEqual(rig.prompts.count, 1)
        XCTAssertEqual(rig.prompts[0], 120, accuracy: 0.5)
        XCTAssertEqual(rig.events.first?.event, .promptNow(silentFor: 120))
    }

    func test_voiceBeforeGraceEndsSwitchesToThirtySeconds() {
        var rig = Rig()
        rig.run(60, system: false)
        rig.run(3, system: true)
        let voiceEnd = rig.now
        rig.run(35, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
        XCTAssertEqual(rig.prompts[0] - voiceEnd, 30, accuracy: 0.6)
    }

    // MARK: - Either track counts

    func test_micVoiceAloneKeepsItQuiet() {
        var rig = Rig()
        rig.run(5, system: true, mic: false)
        // The call ended (system silent) but the user keeps talking into the mic.
        rig.run(120, system: false, mic: true)
        XCTAssertTrue(rig.prompts.isEmpty)
    }

    func test_systemVoiceAloneKeepsItQuiet() {
        var rig = Rig()
        rig.run(5, system: false, mic: true)
        rig.run(120, system: true, mic: false)
        XCTAssertTrue(rig.prompts.isEmpty)
    }

    func test_mic_absent_systemSilent_stillPromptsOnSystemObservationsAlone() {
        var rig = Rig()
        rig.run(5, system: true, mic: nil)
        rig.run(40, system: false, mic: nil)
        XCTAssertEqual(rig.prompts.count, 1)
    }

    func test_systemAbsent_micOnly_works() {
        var rig = Rig()
        rig.run(5, system: nil, mic: true)
        rig.run(40, system: nil, mic: false)
        XCTAssertEqual(rig.prompts.count, 1)
    }

    // MARK: - Sustained voice requirement

    func test_singleSpuriousVoiceFramesDoNotResetTheTimer() {
        var rig = Rig()
        rig.run(5, system: true)
        let voiceEnd = rig.now
        // Silence with one isolated "voice" frame every 5 s (a click the VAD misread).
        for _ in 0..<8 {
            rig.run(5, system: false)
            rig.run(0.25, system: true)
        }
        XCTAssertEqual(rig.prompts.count, 1)
        XCTAssertEqual(rig.prompts[0] - voiceEnd, 30, accuracy: 1.5)
    }

    func test_twoConsecutiveVoiceFramesStillDoNotCount() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(20, system: false)
        rig.run(2 * 0.256, system: true)     // two frames: 0.256 s of run, below 0.5
        rig.run(12, system: false)
        XCTAssertEqual(rig.prompts.count, 1, "a 0.5 s blip must not have restarted the countdown")
    }

    func test_threeConsecutiveFramesCountAsVoice() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(20, system: false)
        rig.run(3 * 0.256, system: true)     // 0.512 s run
        let voiceEnd = rig.now
        rig.run(40, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
        XCTAssertEqual(rig.prompts[0] - voiceEnd, 30, accuracy: 0.6)
    }

    func test_oneNonVoiceFrameInsideSpeechDoesNotBreakTheRun() {
        var m = MeetingSilenceMonitor()
        var t: TimeInterval = 0
        // v v . v v v : the dip is one frame, within runGapTolerance.
        for voice in [true, true, false, true, true, true] {
            t += 0.256
            _ = m.observe(track: .system, at: t, voice: voice)
        }
        XCTAssertTrue(m.hasHeardVoice)
    }

    func test_voiceFramesOnDifferentTracksAreNotStitchedIntoARun() {
        var m = MeetingSilenceMonitor()
        var t: TimeInterval = 0
        // Alternating single frames: system, mic, system, mic … 10 frames, no track ever has 0.5 s.
        for i in 0..<10 {
            t += 0.256
            _ = m.observe(track: i % 2 == 0 ? .system : .mic, at: t, voice: true)
            _ = m.observe(track: i % 2 == 0 ? .mic : .system, at: t, voice: false)
        }
        XCTAssertFalse(m.hasHeardVoice)
    }

    // MARK: - Dismiss and re-arm

    func test_voiceWhilePromptShowingDismissesIt() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(35, system: false)
        XCTAssertTrue(rig.monitor.isPromptShowing)
        rig.run(2, mic: true)
        XCTAssertEqual(rig.dismissals.count, 1)
        XCTAssertFalse(rig.monitor.isPromptShowing)
    }

    func test_afterDismissByVoiceItPromptsAgainAfterAFreshThirtySeconds() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(35, system: false)
        rig.run(3, mic: true)
        let voiceEnd = rig.now
        rig.run(29, system: false, mic: false)
        XCTAssertEqual(rig.prompts.count, 1, "only the first prompt so far")
        rig.run(5, system: false, mic: false)
        XCTAssertEqual(rig.prompts.count, 2)
        XCTAssertEqual(rig.prompts[1] - voiceEnd, 30, accuracy: 0.6)
    }

    func test_promptDoesNotRepeatWhileItIsShowing() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(300, system: false)
        XCTAssertEqual(rig.prompts.count, 1, "an unanswered prompt is neither re-sent nor escalated")
    }

    // MARK: - Keep Recording

    func test_keepRecordingSilencesItUntilVoiceReturns() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(35, system: false)
        rig.monitor.userChoseKeepRecording()
        XCTAssertFalse(rig.monitor.isPromptShowing)
        rig.run(600, system: false, mic: false)
        XCTAssertEqual(rig.prompts.count, 1, "no second question without speech in between")
    }

    func test_afterKeepRecordingVoiceThenFreshThirtySecondsPromptsAgain() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(35, system: false)
        rig.monitor.userChoseKeepRecording()
        rig.run(60, system: false)
        rig.run(4, mic: true)
        let voiceEnd = rig.now
        rig.run(29, system: false, mic: false)
        XCTAssertEqual(rig.prompts.count, 1)
        rig.run(5, system: false, mic: false)
        XCTAssertEqual(rig.prompts.count, 2)
        XCTAssertEqual(rig.prompts[1] - voiceEnd, 30, accuracy: 0.6)
        XCTAssertTrue(rig.dismissals.isEmpty, "voice after Keep arrives with no prompt up, so nothing to dismiss")
    }

    func test_keepRecordingBlipDoesNotRearm() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(35, system: false)
        rig.monitor.userChoseKeepRecording()
        rig.run(0.256, system: true)         // one spurious frame is not "voice heard again"
        rig.run(200, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
    }

    // MARK: - Gaps / stalls

    func test_stallDoesNotProduceAFalsePrompt() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(10, system: false)
        // Detector goes away for 5 minutes: no observations, only timer ticks.
        let stallEnd = rig.now + 300
        while rig.now < stallEnd {
            rig.now += 1
            rig.record(rig.monitor.advance(to: rig.now))
        }
        XCTAssertTrue(rig.prompts.isEmpty, "a stalled detector has said nothing about the room")
    }

    func test_countdownRestartsAfterAStall() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(10, system: false)
        rig.now += 300                         // stall
        let resumed = rig.now
        rig.run(40, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
        // Counted from when observation resumed, not from the voice 5 minutes ago.
        XCTAssertEqual(rig.prompts[0] - resumed, 30, accuracy: 1.0)
    }

    func test_stallAfterPartialSilenceDoesNotCarryTheEarlierSilenceOver() {
        var rig = Rig()
        rig.run(5, system: true)
        rig.run(25, system: false)             // 25 s of silence observed
        rig.now += 60                          // then 60 s of nothing
        let resumed = rig.now
        rig.run(10, system: false)             // 10 more s observed
        XCTAssertTrue(rig.prompts.isEmpty, "25 + 10 observed seconds are not contiguous")
        rig.run(25, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
        XCTAssertEqual(rig.prompts[0] - resumed, 30, accuracy: 1.0)
    }

    func test_oneTrackStallingWhileAnotherReportsIsNotAStall() {
        var rig = Rig()
        rig.run(5, system: true, mic: true)
        rig.run(40, system: false, mic: nil)   // mic died, system keeps reporting silence
        XCTAssertEqual(rig.prompts.count, 1)
    }

    func test_neverPromptsBeforeFirstObservation() {
        var m = MeetingSilenceMonitor()
        // Model still downloading: the timer ticks for ten minutes and nothing is observed.
        var t: TimeInterval = 0
        var events: [MeetingSilenceMonitor.Event] = []
        while t < 600 {
            t += 1
            if let e = m.advance(to: t) { events.append(e) }
        }
        XCTAssertTrue(events.isEmpty)
    }

    func test_lateDetectorStartMeasuresGraceFromFirstObservation() {
        var rig = Rig()
        rig.now = 90                           // VAD became ready 90 s into the recording
        rig.run(100, system: false)
        XCTAssertTrue(rig.prompts.isEmpty, "only 100 s of audio was ever analysed, less than the 120 s grace")
        rig.run(25, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
    }

    func test_backwardsTimestampsAreClamped() {
        var m = MeetingSilenceMonitor()
        _ = m.observe(track: .system, at: 10, voice: false)
        _ = m.observe(track: .mic, at: 5, voice: false)          // must not rewind or crash
        XCTAssertNil(m.advance(to: 10.1))
    }

    // MARK: - Configuration

    func test_customThresholdsAreHonoured() {
        var rig = Rig(config: MeetingSilenceConfig(silenceTimeout: 10, initialGrace: 20))
        rig.run(3, system: true)
        rig.run(15, system: false)
        XCTAssertEqual(rig.prompts.count, 1)
        XCTAssertEqual(rig.events.first?.event, .promptNow(silentFor: 10))
    }
}
