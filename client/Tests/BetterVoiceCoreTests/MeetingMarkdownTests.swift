import XCTest
@testable import BetterVoiceCore

final class MeetingMarkdownTests: XCTestCase {

    private let utc = TimeZone(identifier: "UTC")!
    private let labels = MeetingMarkdown.MetadataLabels(date: "Date", duration: "Duration", speakers: "Speakers", engine: "Engine")

    private var date: Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        return cal.date(from: DateComponents(year: 2026, month: 12, day: 4, hour: 14, minute: 30))!
    }

    private func seg(_ text: String, speaker: String?, start: TimeInterval = 0) -> MeetingSegment {
        MeetingSegment(text: text, startTime: start, endTime: start + 1, speakerId: speaker, isFinal: true)
    }

    // MARK: - Metadata lines

    func test_metadataHasDateDurationSpeakersAndEngine() {
        let lines = MeetingMarkdown.metadataLines(
            date: date, duration: 3723, speakerCount: 3, engineID: "parakeet-tdt-v3", labels: labels, timeZone: utc
        )
        XCTAssertEqual(lines, [
            "Date: 2026-12-04 14:30",
            "Duration: 1h 2m 3s",
            "Speakers: 3",
            "Engine: parakeet-tdt-v3",
        ])
    }

    func test_metadataOmitsSpeakersAndEngineWhenUnknown() {
        let lines = MeetingMarkdown.metadataLines(
            date: date, duration: 59, speakerCount: nil, engineID: nil, labels: labels, timeZone: utc
        )
        XCTAssertEqual(lines, ["Date: 2026-12-04 14:30", "Duration: 0m 59s"])
    }

    func test_metadataTreatsZeroSpeakersAndEmptyEngineAsUnknown() {
        let lines = MeetingMarkdown.metadataLines(
            date: date, duration: 60, speakerCount: 0, engineID: "", labels: labels, timeZone: utc
        )
        XCTAssertEqual(lines.count, 2)
    }

    func test_durationFormatting() {
        XCTAssertEqual(MeetingMarkdown.formatDuration(0), "0m 0s")
        XCTAssertEqual(MeetingMarkdown.formatDuration(125.9), "2m 5s")
        XCTAssertEqual(MeetingMarkdown.formatDuration(3600), "1h 0m 0s")
        XCTAssertEqual(MeetingMarkdown.formatDuration(-5), "0m 0s")
    }

    // MARK: - Speaker count

    func test_distinctSpeakerCountCountsLocalAndRemoteOnce() {
        let segs = [
            seg("a", speaker: SpeakerIds.local),
            seg("b", speaker: "1"),
            seg("c", speaker: "2", start: 5),
            seg("d", speaker: "1", start: 9),
        ]
        XCTAssertEqual(MeetingMarkdown.distinctSpeakerCount(segs), 3)
    }

    func test_distinctSpeakerCountIgnoresEmptyTextAndUnlabeled() {
        let segs = [seg("", speaker: "9"), seg("x", speaker: nil)]
        XCTAssertEqual(MeetingMarkdown.distinctSpeakerCount(segs), 0)
    }

    // MARK: - Rendering

    func test_flatTranscriptHasNoSpeakerHeadings() {
        let md = MeetingMarkdown.renderTranscript(
            title: "Interview",
            metadataLines: ["Date: x"],
            segments: [seg("one", speaker: nil, start: 0), seg("two", speaker: nil, start: 62)],
            speakerPrefix: "Speaker",
            unknownLabel: "Unknown"
        )
        XCTAssertFalse(md.contains("###"))
        XCTAssertTrue(md.contains("`00:00` one"))
        XCTAssertTrue(md.contains("`01:02` two"))
    }

    func test_renderedDocumentLayout() {
        let md = MeetingMarkdown.renderTranscript(
            title: "Meeting - Dec 4, 2026 at 2:30 PM",
            metadataLines: ["Date: 2026-12-04 14:30", "Speakers: 2"],
            segments: [seg("hello", speaker: SpeakerIds.local, start: 1), seg("hi", speaker: "1", start: 4)],
            speakerPrefix: "Speaker",
            unknownLabel: "Unknown",
            localLabel: "Steven"
        )
        XCTAssertEqual(md, """
        # Meeting - Dec 4, 2026 at 2:30 PM

        - Date: 2026-12-04 14:30
        - Speakers: 2

        ---


        ### Steven

        `00:01` hello


        ### Speaker 1

        `00:04` hi


        """)
    }

    func test_namedSpeakersRenderTheirNames() {
        let named = applySpeakerNames(["1": "Dana"], to: [seg("hi", speaker: "1")])
        let md = MeetingMarkdown.renderTranscript(
            title: "T", metadataLines: [], segments: named, speakerPrefix: "Speaker", unknownLabel: "Unknown"
        )
        XCTAssertTrue(md.contains("### Dana"))
        XCTAssertFalse(md.contains("Speaker 1"))
    }
}
