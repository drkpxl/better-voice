import XCTest
@testable import BetterVoiceCore

final class RepetitionLoopDetectorTests: XCTestCase {

    /// The segment turbo actually produced at 2708.9 s of the Weringer tape (truncated copy count
    /// is irrelevant; the real one had ~50).
    private var turboLoop: String {
        "I was married in 17 and " + String(repeating: "I was 17 and ", count: 48) + "I"
    }

    func testRealTurboLoopIsDetected() {
        XCTAssertTrue(RepetitionLoopDetector.isLoop(turboLoop))
        XCTAssertNotNil(RepetitionLoopDetector.reason(forText: turboLoop))
    }

    func testEmphaticRepetitionIsNotALoop() {
        XCTAssertFalse(RepetitionLoopDetector.isLoop("No, no, no."))
        XCTAssertFalse(RepetitionLoopDetector.isLoop("No, no, no, no, no, I told him no."))
        XCTAssertFalse(RepetitionLoopDetector.isLoop("Yes yes yes yes."))
        XCTAssertFalse(RepetitionLoopDetector.isLoop("It was very, very, very, very cold that winter, and the mine was closed for a month."))
    }

    func testTwelveBareRepeatsAtSegmentLevelIsFlaggedButThreeIsNot() {
        XCTAssertTrue(RepetitionLoopDetector.isLoop(String(repeating: "no ", count: 14)))
        XCTAssertFalse(RepetitionLoopDetector.isLoop(String(repeating: "no ", count: 3)))
    }

    func testOrdinaryLongSpeechIsNotALoop() {
        let text = """
        Well, I don't know. I was a pretty small kid, and all I know is that he, as they went down in the mines, \
        they had the timber, you know, to keep the roof from coming in, and my mother would wait at the gate every \
        evening until the shift came up, and if he was late she would start to walk down toward the shaft, and \
        somebody would always send her back home again before it got dark.
        """
        XCTAssertFalse(RepetitionLoopDetector.isLoop(text))
    }

    func testPunctuationAndCaseDoNotHideALoop() {
        let text = String(repeating: "Thank you, thank you. ", count: 8)
        XCTAssertTrue(RepetitionLoopDetector.isLoop(text))
    }

    func testLoopThatVariesOneWordIsCaughtByTrigramDiversity() {
        var words: [String] = []
        for i in 0..<12 { words += ["and", "then", "we", "went", "to", "the", i % 2 == 0 ? "store" : "shop"] }
        let text = words.joined(separator: " ")
        XCTAssertTrue(RepetitionLoopDetector.isLoop(text))
    }

    func testShortTextIsNeverFlagged() {
        XCTAssertFalse(RepetitionLoopDetector.isLoop(""))
        XCTAssertFalse(RepetitionLoopDetector.isLoop("you"))
    }

    func testLoopSpansFindsTheSegmentAndLeavesNeighboursAlone() {
        let segments = [
            TimedSegment(text: "Hmm.", start: 2702.88, end: 2703.88),
            TimedSegment(text: "Must be, uh,", start: 2706.88, end: 2708.88),
            TimedSegment(text: turboLoop, start: 2708.88, end: 2738.88),
            TimedSegment(text: "He was working in that station now.", start: 2738.88, end: 2742.88),
        ]
        let spans = RepetitionLoopDetector.loopSpans(in: segments)
        XCTAssertEqual(spans.count, 1)
        XCTAssertEqual(spans.first?.indices, 2..<3)
    }

    func testAdjacentLoopingSegmentsMergeIntoOneSpan() {
        let loop = String(repeating: "and so on ", count: 10)
        let segments = [
            TimedSegment(text: "Fine.", start: 0, end: 1),
            TimedSegment(text: loop, start: 1, end: 31),
            TimedSegment(text: loop, start: 31, end: 61),
            TimedSegment(text: "Okay then.", start: 61, end: 63),
        ]
        XCTAssertEqual(RepetitionLoopDetector.loopSpans(in: segments).map(\.indices), [1..<3])
    }

    func testIdenticalSegmentsInARowAreALoopButThreeAreNot() {
        func segs(_ n: Int) -> [TimedSegment] {
            (0..<n).map { TimedSegment(text: "Thank you.", start: Double($0) * 30, end: Double($0 + 1) * 30) }
        }
        XCTAssertEqual(RepetitionLoopDetector.loopSpans(in: segs(5)).map(\.indices), [0..<5])
        XCTAssertTrue(RepetitionLoopDetector.loopSpans(in: segs(3)).isEmpty)
    }

    func testNoSpansForCleanTranscript() {
        let segments = [
            TimedSegment(text: "I was born in 1910.", start: 0, end: 4),
            TimedSegment(text: "We moved to Bakersfield when I was seven.", start: 4, end: 9),
        ]
        XCTAssertTrue(RepetitionLoopDetector.loopSpans(in: segments).isEmpty)
    }

    // MARK: re-run seam

    func testRerunSentencesAlreadyTranscribedJustBeforeAreDropped() {
        let before = "Well, yes, it was right there. Let me see. Well, it was right there on Chester Avenue. I can't think of just what..."
        let rerun = [TimedSegment(
            text: "Yes, it was right there. Let me see. Well, it was right there on Chester Avenue. I can't think of just what...",
            start: 591, end: 599.7
        )]
        let result = RepetitionLoopDetector.droppingRepeatedLead(of: rerun, after: before)
        XCTAssertEqual(result.dropped, 4)
        XCTAssertTrue(result.kept.isEmpty)
    }

    func testOnlyTheLeadingRepeatsAreDroppedAndNewSpeechIsKept() {
        let before = "Do you recall its location? Well, yes, it was right there."
        let rerun = [TimedSegment(text: "Well, yes, it was right there. And right across the street was the theatre.", start: 10, end: 20)]
        let result = RepetitionLoopDetector.droppingRepeatedLead(of: rerun, after: before)
        XCTAssertEqual(result.dropped, 1)
        XCTAssertEqual(result.kept.map(\.text), ["And right across the street was the theatre."])
        XCTAssertEqual(result.kept.first!.end, 20, accuracy: 1e-9)
    }

    func testShortSentencesAndUnrelatedTextAreNeverDropped() {
        let rerun = [TimedSegment(text: "Yes. It was on Chester Avenue.", start: 0, end: 4)]
        let result = RepetitionLoopDetector.droppingRepeatedLead(of: rerun, after: "Yes. Something else entirely was said here.")
        XCTAssertEqual(result.dropped, 0)
        XCTAssertEqual(result.kept.map(\.text), ["Yes.", "It was on Chester Avenue."])
    }
}
