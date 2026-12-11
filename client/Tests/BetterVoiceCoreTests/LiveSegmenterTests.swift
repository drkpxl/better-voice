import XCTest
@testable import BetterVoiceCore

final class LiveSegmenterTests: XCTestCase {
    private let rate = 16_000

    /// `seconds` of tone (speech) or near-silence.
    private func audio(_ seconds: Double, speech: Bool) -> [Float] {
        let n = Int(seconds * Double(rate))
        let amp: Float = speech ? 0.1 : 0.0005
        return (0..<n).map { amp * sin(Float($0) * 0.07) }
    }

    /// Feed `samples` in 100 ms slices, collecting every action.
    private func feed(_ seg: inout LiveSegmenter, _ samples: [Float]) -> [LiveSegmenter.Action] {
        var actions: [LiveSegmenter.Action] = []
        var i = 0
        let step = rate / 10
        while i < samples.count {
            seg.ingest(Array(samples[i..<min(samples.count, i + step)]))
            while let a = seg.next() { actions.append(a) }
            i += step
        }
        return actions
    }

    func testSilenceNeverTriggersAPass() {
        var seg = LiveSegmenter()
        XCTAssertTrue(feed(&seg, audio(5, speech: false)).isEmpty)
    }

    func testPassesWhileSpeakingAndOnPause() {
        var seg = LiveSegmenter()
        let actions = feed(&seg, audio(0.5, speech: false) + audio(3, speech: true) + audio(0.5, speech: false))
        let passes = actions.filter { if case .transcribe = $0 { return true } else { return false } }
        XCTAssertGreaterThanOrEqual(passes.count, 4, "re-runs while speaking plus one on the pause")
        // Every pass covers the utterance from its start: the growing window that lets text revise.
        for case .transcribe(let range) in passes { XCTAssertEqual(range.lowerBound, 0) }
        XCTAssertFalse(actions.contains { if case .commit = $0 { return true } else { return false } })
    }

    func testLongPauseCommitsAfterMinimumLength() {
        var seg = LiveSegmenter()
        let actions = feed(&seg, audio(7, speech: true) + audio(1.5, speech: false))
        let commits = actions.compactMap { a -> Range<Int>? in if case .commit(let r) = a { return r } else { return nil } }
        XCTAssertEqual(commits.count, 1)
        XCTAssertEqual(commits.first?.lowerBound, 0)
        // Cut just after the speech ends (7 s plus the 0.3 s pad), inside the pause.
        XCTAssertEqual(Double(commits.first!.upperBound) / Double(rate), 7.3, accuracy: 0.11)
    }

    func testShortUtteranceIsNotCommittedAtAPause() {
        var seg = LiveSegmenter()
        let actions = feed(&seg, audio(3, speech: true) + audio(2, speech: false))
        XCTAssertFalse(actions.contains { if case .commit = $0 { return true } else { return false } })
    }

    func testCapCommitsAtTheLatestPause() {
        var seg = LiveSegmenter()
        // 12 s speech, 0.5 s pause, 10 s speech: hits the 20 s cap with no long pause.
        let actions = feed(&seg, audio(12, speech: true) + audio(0.5, speech: false) + audio(10, speech: true))
        let commits = actions.compactMap { a -> Range<Int>? in if case .commit(let r) = a { return r } else { return nil } }
        XCTAssertEqual(commits.count, 1)
        let cut = Double(commits[0].upperBound) / Double(rate)
        XCTAssertGreaterThan(cut, 12.0)
        XCTAssertLessThan(cut, 12.5)
        // Passes after the commit start at the cut.
        if let last = actions.last, case .transcribe(let range) = last {
            XCTAssertEqual(range.lowerBound, commits[0].upperBound)
        } else {
            XCTFail("expected a pass over the new utterance")
        }
    }

    func testNoPauseAtAllStillCommitsAtTheCap() {
        var seg = LiveSegmenter()
        let actions = feed(&seg, audio(25, speech: true))
        XCTAssertTrue(actions.contains { if case .commit = $0 { return true } else { return false } })
        for case .transcribe(let range) in actions {
            XCTAssertLessThanOrEqual(Double(range.count) / Double(rate), 20.2, "a pass never exceeds the cap")
        }
    }
}
