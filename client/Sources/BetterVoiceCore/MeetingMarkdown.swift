import Foundation

/// Pure Markdown rendering for a transcript. File IO stays in the BetterVoice layer; all
/// human-facing strings (title, metadata labels, speaker labels) are passed in already localized
/// so BetterVoiceCore stays free of the localization layer.
public enum MeetingMarkdown {

    /// Localized labels for the metadata lines. Passed in for the reason above.
    public struct MetadataLabels: Sendable {
        public let date: String
        public let duration: String
        public let speakers: String
        public let engine: String

        public init(date: String, duration: String, speakers: String, engine: String) {
            self.date = date
            self.duration = duration
            self.speakers = speakers
            self.engine = engine
        }
    }

    /// The `- Label: value` metadata lines under the title: date, duration, speaker count and the
    /// engine that produced the transcript. A nil or empty `speakerCount` / `engineID` leaves that
    /// line out rather than printing something untrue (a transcript from an engine that did not
    /// report itself, or one where diarization found nobody).
    public static func metadataLines(
        date: Date,
        duration: TimeInterval,
        speakerCount: Int?,
        engineID: String?,
        labels: MetadataLabels,
        timeZone: TimeZone = .current
    ) -> [String] {
        var lines = [
            "\(labels.date): \(formatDate(date, timeZone: timeZone))",
            "\(labels.duration): \(formatDuration(duration))",
        ]
        if let speakerCount, speakerCount > 0 {
            lines.append("\(labels.speakers): \(speakerCount)")
        }
        if let engineID, !engineID.isEmpty {
            lines.append("\(labels.engine): \(engineID)")
        }
        return lines
    }

    /// Render the speaker-grouped transcript. `metadataLines` are emitted as `- line`.
    ///
    /// A transcript in which no segment carries a speaker (a single-speaker import, or one where
    /// diarization found nobody) gets no `###` headings at all: one "Unknown" heading above the
    /// whole text says nothing.
    public static func renderTranscript(
        title: String,
        metadataLines: [String],
        segments: [MeetingSegment],
        speakerPrefix: String,
        unknownLabel: String,
        localLabel: String = "You"
    ) -> String {
        var md = "# \(title)\n\n"
        for line in metadataLines {
            md += "- \(line)\n"
        }
        md += "\n---\n\n"

        let spoken = segments.filter { !$0.text.isEmpty }
        let anyLabeled = spoken.contains { $0.speakerLabel(prefix: speakerPrefix, localLabel: localLabel) != nil }

        var currentSpeaker = ""
        for segment in spoken {
            let time = formatTimestamp(segment.startTime)
            if anyLabeled {
                let speaker = segment.speakerLabel(prefix: speakerPrefix, localLabel: localLabel) ?? unknownLabel
                if speaker != currentSpeaker {
                    currentSpeaker = speaker
                    md += "\n### \(speaker)\n\n"
                }
            }
            md += "`\(time)` \(segment.text)\n\n"
        }
        return md
    }

    /// How many distinct speakers have text in `segments` (the local user counts as one).
    public static func distinctSpeakerCount(_ segments: [MeetingSegment]) -> Int {
        Set(segments.filter { !$0.text.isEmpty }.compactMap(\.speakerId)).count
    }

    /// MM:SS timestamp.
    public static func formatTimestamp(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        return String(format: "%02d:%02d", total / 60, total % 60)
    }

    /// `"1h 2m 3s"`, or `"2m 3s"` under an hour.
    public static func formatDuration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds))
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        return h > 0 ? "\(h)h \(m)m \(s)s" : "\(m)m \(s)s"
    }

    /// `"2026-12-04 14:30"`, fixed format regardless of the device's locale.
    public static func formatDate(_ date: Date, timeZone: TimeZone = .current) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = timeZone
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter.string(from: date)
    }
}
