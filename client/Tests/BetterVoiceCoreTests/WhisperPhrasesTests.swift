import XCTest
@testable import BetterVoiceCore

final class WhisperPhrasesTests: XCTestCase {

    func testSingleSentenceSegmentIsOnePhraseWithTheSegmentsSpan() {
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: "It was on Chester Avenue.", start: 37, end: 39)])
        XCTAssertEqual(phrases, [Phrase(text: "It was on Chester Avenue.", start: 37, end: 39)])
    }

    func testMultiSentenceSegmentSplitsAndApportionsByCharacterCount() {
        // 5 + 15 characters -> a quarter and three quarters of the 8 s span.
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: "Yes. Fifteen chars!!", start: 10, end: 18)])
        XCTAssertEqual(phrases.map(\.text), ["Yes.", "Fifteen chars!!"])
        XCTAssertEqual(phrases[0].start, 10, accuracy: 1e-9)
        XCTAssertEqual(phrases[0].end, 10 + 8 * 4.0 / 19.0, accuracy: 1e-9)
        XCTAssertEqual(phrases[1].start, phrases[0].end, accuracy: 1e-9)
        XCTAssertEqual(phrases[1].end, 18, accuracy: 1e-9)
    }

    func testPiecesAreContiguousAndCoverTheSegmentExactly() {
        let seg = TimedSegment(text: "Well, I don't know. I was a pretty small kid! Do you remember? No.", start: 50, end: 60)
        let phrases = WhisperPhrases.phrases(from: [seg])
        XCTAssertEqual(phrases.count, 4)
        XCTAssertEqual(phrases.first?.start, 50)
        XCTAssertEqual(phrases.last?.end, 60)
        for (a, b) in zip(phrases, phrases.dropFirst()) { XCTAssertEqual(a.end, b.start, accuracy: 1e-12) }
        for p in phrases { XCTAssertGreaterThan(p.end, p.start) }
    }

    func testAbbreviationsInitialsAndDecimalsDoNotSplit() {
        XCTAssertEqual(WhisperPhrases.sentences(in: "He worked at the old J.C. Penney place. It closed."),
                       ["He worked at the old J.C. Penney place.", "It closed."])
        XCTAssertEqual(WhisperPhrases.sentences(in: "Mr. Smith paid 3.5 dollars. Fine."),
                       ["Mr. Smith paid 3.5 dollars.", "Fine."])
        XCTAssertEqual(WhisperPhrases.sentences(in: "Dr. Jones came."), ["Dr. Jones came."])
    }

    func testSentenceEndingInIIsStillASplit() {
        XCTAssertEqual(WhisperPhrases.sentences(in: "So did I. Then we left."), ["So did I.", "Then we left."])
    }

    func testEllipsisQuotesAndQuestionMarks() {
        XCTAssertEqual(WhisperPhrases.sentences(in: "He said \"stop.\" Then he left..."), ["He said \"stop.\"", "Then he left..."])
        XCTAssertEqual(WhisperPhrases.sentences(in: "On Chester? Yes."), ["On Chester?", "Yes."])
        // A period before a lowercase word is not a sentence end; a question mark still is.
        XCTAssertEqual(WhisperPhrases.sentences(in: "and then... we went home. okay?"), ["and then... we went home. okay?"])
        XCTAssertEqual(WhisperPhrases.sentences(in: "Really? yes."), ["Really?", "yes."])
    }

    func testCJKSplitsWithoutSpaces() {
        XCTAssertEqual(WhisperPhrases.sentences(in: "今天天气很好。我们去公园吧！"), ["今天天气很好。", "我们去公园吧！"])
    }

    func testTextWithoutPunctuationStaysWhole() {
        XCTAssertEqual(WhisperPhrases.sentences(in: "and so we went down to the river"), ["and so we went down to the river"])
    }

    func testBlankSegmentsAreDropped() {
        let phrases = WhisperPhrases.phrases(from: [
            TimedSegment(text: "   ", start: 0, end: 1),
            TimedSegment(text: "Hello there.", start: 1, end: 2),
        ])
        XCTAssertEqual(phrases.map(\.text), ["Hello there."])
    }

    func testZeroLengthSegmentStillYieldsPhrasesWithoutNegativeSpans() {
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: "One. Two.", start: 5, end: 5)])
        XCTAssertEqual(phrases.count, 2)
        for p in phrases { XCTAssertEqual(p.start, 5); XCTAssertEqual(p.end, 5) }
    }

    // MARK: long run-ons

    func testRunOnWithNoPunctuationIsCutIntoPiecesNearTheMaximumLength() {
        let text = "and I forget how well he went to work in his brewery as a bartender and after her husband died he kept on attending the bar and then he married her and after they were married then from that union my husband and his sister were born"
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: text, start: 418, end: 442.6)])
        XCTAssertGreaterThanOrEqual(phrases.count, 3)
        XCTAssertEqual(phrases.first?.start, 418)
        XCTAssertEqual(phrases.last?.end ?? 0, 442.6, accuracy: 1e-9)
        for (a, b) in zip(phrases, phrases.dropFirst()) { XCTAssertEqual(a.end, b.start, accuracy: 1e-9) }
        for p in phrases { XCTAssertLessThanOrEqual(p.end - p.start, 12, "piece \(p.text)") }
        // No words lost, none reordered.
        XCTAssertEqual(phrases.map(\.text).joined(separator: " "), text)
    }

    func testCutsPreferCommasThenConjunctions() {
        let text = "We went down to the old mill by the river and walked along the bank for a long while, and after that we came back up the hill toward the house"
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: text, start: 0, end: 16)])
        XCTAssertEqual(phrases.count, 2)
        XCTAssertTrue(phrases[0].text.hasSuffix("while,"), phrases[0].text)
        XCTAssertTrue(phrases[1].text.hasPrefix("and after"), phrases[1].text)
    }

    func testShortSentencesAreNeverCut() {
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: "It was on Chester Avenue and it was new at first, you know", start: 0, end: 7.9)])
        XCTAssertEqual(phrases.count, 1)
    }

    func testLongSpanWithTooFewWordsToCutIsLeftAlone() {
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: "Hmm.", start: 0, end: 30)])
        XCTAssertEqual(phrases, [Phrase(text: "Hmm.", start: 0, end: 30)])
    }

    func testEachLongSentenceInASegmentIsCutWithinItsOwnShare() {
        let a = String(repeating: "word ", count: 40).trimmingCharacters(in: .whitespaces) + "."
        let b = "Short one."
        let phrases = WhisperPhrases.phrases(from: [TimedSegment(text: a + " " + b, start: 0, end: 30)])
        XCTAssertEqual(phrases.last?.text, b)
        XCTAssertEqual(phrases.last?.end ?? 0, 30, accuracy: 1e-9)
        XCTAssertGreaterThan(phrases.count, 2)
    }
}
