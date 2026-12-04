import XCTest
@testable import BetterVoiceCore

final class TranscriptNamingTests: XCTestCase {

    private let utc = TimeZone(identifier: "UTC")!

    /// 2026-12-04 14:30:00 UTC.
    private var date: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 14, minute: 30))!
    }

    // MARK: - Title

    func test_liveRecordingTitleIsDateAndTime() {
        XCTAssertEqual(
            TranscriptNaming.title(for: .liveRecording, date: date, timeZone: utc),
            "Meeting - Dec 4, 2026 at 2:30 PM"
        )
    }

    func test_morningTimeHasNoLeadingZero() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        let early = cal.date(from: DateComponents(year: 2026, month: 1, day: 9, hour: 9, minute: 5))!
        XCTAssertEqual(
            TranscriptNaming.title(for: .liveRecording, date: early, timeZone: utc),
            "Meeting - Jan 9, 2026 at 9:05 AM"
        )
    }

    func test_titleFollowsTheTimeZoneItIsGiven() {
        let tokyo = TimeZone(identifier: "Asia/Tokyo")!
        XCTAssertEqual(
            TranscriptNaming.title(for: .liveRecording, date: date, timeZone: tokyo),
            "Meeting - Dec 4, 2026 at 11:30 PM"
        )
    }

    func test_importedFileTitleIsTheFileNameWithoutExtension() {
        XCTAssertEqual(
            TranscriptNaming.title(for: .importedFile(name: "Q3 Roadmap Sync.m4a"), date: date, timeZone: utc),
            "Q3 Roadmap Sync"
        )
    }

    func test_importedFileTitleKeepsInnerDots() {
        XCTAssertEqual(
            TranscriptNaming.title(for: .importedFile(name: "call.2026.11.30.wav"), date: date, timeZone: utc),
            "call.2026.11.30"
        )
    }

    func test_importedFileWithUnusableNameFallsBackToTheLiveTitle() {
        XCTAssertEqual(
            TranscriptNaming.title(for: .importedFile(name: ""), date: date, timeZone: utc),
            "Meeting - Dec 4, 2026 at 2:30 PM"
        )
    }

    // MARK: - File name

    func test_liveFileName() {
        XCTAssertEqual(
            TranscriptNaming.fileName(for: .liveRecording, date: date, timeZone: utc),
            "2026-12-04 1430 Meeting.md"
        )
    }

    func test_importedFileName() {
        XCTAssertEqual(
            TranscriptNaming.fileName(for: .importedFile(name: "Interview.m4a"), date: date, timeZone: utc),
            "2026-12-04 1430 Interview.md"
        )
    }

    func test_fileNameNeverContainsPathSeparators() {
        let name = TranscriptNaming.fileName(for: .importedFile(name: "a/b:c\\d.mp3"), date: date, timeZone: utc)
        XCTAssertEqual(name, "2026-12-04 1430 a-b-c-d.md")
    }

    // MARK: - Sanitizing

    func test_sanitizeCollapsesWhitespaceAndTrims() {
        XCTAssertEqual(TranscriptNaming.sanitizedFileComponent("  a \t  b\n c  "), "a b c")
    }

    func test_sanitizeDropsLeadingDots() {
        XCTAssertEqual(TranscriptNaming.sanitizedFileComponent("..hidden"), "hidden")
        XCTAssertEqual(TranscriptNaming.sanitizedFileComponent("..."), "")
    }

    func test_sanitizeCapsLength() {
        let long = String(repeating: "x", count: 300)
        XCTAssertEqual(TranscriptNaming.sanitizedFileComponent(long).count, 80)
        XCTAssertEqual(TranscriptNaming.sanitizedFileComponent("abcdef", maxLength: 3), "abc")
    }

    func test_sanitizeKeepsNonLatinNames() {
        XCTAssertEqual(TranscriptNaming.sanitizedFileComponent("会议记录"), "会议记录")
    }

    // MARK: - Unique names

    func test_uniqueNameIsUnchangedWhenFree() {
        XCTAssertEqual(TranscriptNaming.uniqueFileName("a.md", isTaken: { _ in false }), "a.md")
    }

    func test_uniqueNameCountsUpFromTwo() {
        let taken: Set<String> = ["a.md", "a 2.md"]
        XCTAssertEqual(TranscriptNaming.uniqueFileName("a.md", isTaken: { taken.contains($0) }), "a 3.md")
    }

    func test_uniqueNameKeepsTheExtensionLast() {
        let taken: Set<String> = ["2026-12-04 1430 Meeting.md"]
        XCTAssertEqual(
            TranscriptNaming.uniqueFileName("2026-12-04 1430 Meeting.md", isTaken: { taken.contains($0) }),
            "2026-12-04 1430 Meeting 2.md"
        )
    }
}
