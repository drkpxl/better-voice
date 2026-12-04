import Foundation
import BetterVoiceCore

/// The transcript as a document: title, metadata and speaker-labelled turns rendered to Markdown.
/// The localized words are supplied here so `BetterVoiceCore`'s renderer stays free of the
/// localization layer; the layout itself is `MeetingMarkdown`'s.
///
/// Shared by `MeetingSession` (the result screen and the safety copy) and the headless
/// `--bench-meeting` entry point, so what the bench prints is what the app shows.
@MainActor
enum TranscriptDocument {

    struct Rendered {
        let title: String
        let markdown: String
    }

    /// Renders `result`, labelling remote speakers with `speakerNames` (speaker id -> name; ids
    /// without an entry stay "Speaker N") and the local user's own track with their configured name
    /// or "You".
    ///
    /// `speakerCount` is what the metadata reports; pass nil to leave the line out. Callers know
    /// something the segments can't say, namely that a single-speaker import has one speaker even
    /// though no segment carries an id.
    static func render(
        result: MeetingResult,
        source: TranscriptNaming.Source,
        speakerNames: [String: String],
        speakerCount: Int?
    ) -> Rendered {
        let title = TranscriptNaming.title(for: source, date: result.date)
        let metadata = MeetingMarkdown.metadataLines(
            date: result.date,
            duration: result.duration,
            speakerCount: speakerCount,
            engineID: result.engineID,
            labels: MeetingMarkdown.MetadataLabels(
                date: t("Date"),
                duration: t("Duration"),
                speakers: t("Speakers"),
                engine: t("Engine")
            )
        )
        let markdown = MeetingMarkdown.renderTranscript(
            title: title,
            metadataLines: metadata,
            segments: applySpeakerNames(speakerNames, to: result.segments),
            speakerPrefix: t("Speaker"),
            unknownLabel: t("Unknown"),
            localLabel: RuntimeConfig.shared.userName ?? t("You")
        )
        return Rendered(title: title, markdown: markdown)
    }

    /// What the metadata should say about speakers: one for a single-speaker import, otherwise how
    /// many distinct voices diarization found (nil when it found none, so the line is omitted
    /// rather than claiming a count it doesn't have).
    static func speakerCount(for result: MeetingResult, speakerMode: SpeakerMode) -> Int? {
        if speakerMode == .single {
            return result.segments.contains { !$0.text.isEmpty } ? 1 : nil
        }
        let count = MeetingMarkdown.distinctSpeakerCount(result.segments)
        return count > 0 ? count : nil
    }
}
