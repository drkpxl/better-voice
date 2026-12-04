import Foundation

/// Meeting transcript segment. One per `SegmentBuffer` flush, or one per speaker turn after
/// diarization.
///
/// `MeetingSegmentRecord` (the streamed history file) is written through `JSONLWriter.append`,
/// which is `Encodable`-only, and nothing in the app or in `bench/` ever decodes those files, so
/// the fields that used to carry a cleanup stage's before/after left no migration behind.
///
/// - speakerName: assigned by the user on the result screen (session-level, not persisted)
public struct MeetingSegment: Sendable, Identifiable {
    public let id = UUID()
    public let text: String
    public let startTime: TimeInterval   // Seconds relative to the start of the meeting
    public let endTime: TimeInterval
    public let speakerId: String?        // Speaker ID assigned by FluidAudio
    public let isFinal: Bool
    public let speakerName: String?      // User-specified speaker name (nullable)
    /// The speaker's voice embedding from diarization (nil for the local "me" speaker
    /// or when diarization didn't run), retained for cross-meeting fingerprinting.
    public let speakerEmbedding: [Float]?
    /// Alignment confidence 0…1 (nil when unknown).
    public let speakerConfidence: Double?

    public init(
        text: String,
        startTime: TimeInterval,
        endTime: TimeInterval,
        speakerId: String?,
        isFinal: Bool,
        speakerName: String? = nil,
        speakerEmbedding: [Float]? = nil,
        speakerConfidence: Double? = nil
    ) {
        self.text = text
        self.startTime = startTime
        self.endTime = endTime
        self.speakerId = speakerId
        self.isFinal = isFinal
        self.speakerName = speakerName
        self.speakerEmbedding = speakerEmbedding
        self.speakerConfidence = speakerConfidence
    }

    /// Display label for the speaker. Prefers the user-specified name, then the local-user
    /// label for the local speaker id, otherwise "<prefix> <id>".
    /// `prefix` and `localLabel` are passed in by the caller (already localized), keeping
    /// BetterVoiceCore independent of the localization layer. `localLabel` defaults to "You".
    public func speakerLabel(prefix: String, localLabel: String = "You") -> String? {
        resolveSpeakerLabel(speakerId: speakerId, speakerName: speakerName, prefix: prefix, localLabel: localLabel)
    }
}

/// Meeting result.
public struct MeetingResult: Sendable {
    public let segments: [MeetingSegment]
    public let duration: TimeInterval
    public let audioPath: String?
    public let date: Date
    /// Which speech engine produced the text (`Transcript.engineID`), so a transcript records where
    /// it came from. Nil only for results built without a transcription, which no shipping path does.
    public let engineID: String?

    public init(
        segments: [MeetingSegment],
        duration: TimeInterval,
        audioPath: String?,
        date: Date = Date(),
        engineID: String? = nil
    ) {
        self.segments = segments
        self.duration = duration
        self.audioPath = audioPath
        self.date = date
        self.engineID = engineID
    }
}
