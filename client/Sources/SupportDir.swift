import Foundation

/// The fixed Application Support directory that holds Better Voice's support files:
/// `speakers.json` (cross-meeting voice fingerprint book), `vocabulary.md` (user-edited),
/// `meeting-history.jsonl` (per-segment streaming durability), the `LiveMeetings/` recordings, and
/// `Transcripts/`, where every finished transcript is kept as a Markdown file.
///
/// Unlike the old `Workspace` (a user-chosen folder picked during onboarding) this root is simply
/// fixed at `~/Library/Application Support/BetterVoice2/` and auto-created. Only `Transcripts/` is
/// something the user is pointed at (Settings > General > Open Transcripts Folder, and the result
/// screen).
///
/// Static accessors (mirroring the members `Workspace` used to expose, so dependents barely
/// changed when this replaced it) resolve against `url`. Tests and the `--bench-meeting` CLI call
/// `configure(root:)` up front to redirect `url` at an isolated scratch directory instead of the
/// real Application Support path.
enum SupportDir {

    // MARK: - Root

    // `nonisolated(unsafe)`: access is externally synchronized per this type's contract — any
    // override is set once up front (tests / BENCH, before any accessor below is read) and only
    // read afterward, so the Swift 6 mutable-global-state check is opted out of here rather than
    // forcing every path accessor onto the main actor.
    nonisolated(unsafe) private static var overrideRoot: URL?

    /// The support directory root. Defaults to the fixed Application Support path; tests and
    /// the BENCH CLI redirect this via `configure(root:)`.
    static var url: URL {
        overrideRoot ?? defaultRoot
    }

    private static let defaultRoot: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("BetterVoice2", isDirectory: true)
    }()

    /// Redirects `url` at an explicit directory — for tests and the BENCH CLI only. There is no
    /// UserDefaults-backed persistence to opt out of (unlike `Workspace.configure`'s old
    /// `persist:` flag): the real root is fixed, so only tests ever need to override it.
    static func configure(root: URL) {
        overrideRoot = root
        ensureExists()
        Logger.log("SupportDir", "Configured root: \(root.path)")
    }

    // MARK: - Sidecar / document file URLs

    enum FileName {
        static let vocabulary      = "vocabulary.md"
        static let speakers        = "speakers.json"
        static let meetingHistory  = "meeting-history.jsonl"
        static let transcripts     = "Transcripts"
    }

    static var vocabularyURL: URL      { url.appendingPathComponent(FileName.vocabulary) }
    static var speakersURL: URL        { url.appendingPathComponent(FileName.speakers) }
    static var meetingHistoryURL: URL  { url.appendingPathComponent(FileName.meetingHistory) }

    /// Where every finished transcript is written, so closing the window or quitting can't lose one.
    static var transcriptsURL: URL     { url.appendingPathComponent(FileName.transcripts, isDirectory: true) }

    /// `transcriptsURL`, created if needed. Not created at launch: a user who never makes a
    /// transcript never gets an empty folder.
    @discardableResult
    static func ensureTranscriptsExists() -> URL {
        let dir = transcriptsURL
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            Logger.log("SupportDir", "FAILED to create transcripts directory at \(dir.path): \(error)")
        }
        return dir
    }

    // MARK: - Initialization

    /// Create the support directory if it doesn't already exist. Called once at app launch (see
    /// `AppDelegate.applicationDidFinishLaunching`) so it's always present before any dependent
    /// (SpeakerStore, Vocabulary, MeetingHistory) does its first file I/O, and
    /// by `configure(root:)` for tests/BENCH.
    static func ensureExists() {
        let fm = FileManager.default
        guard !fm.fileExists(atPath: url.path) else { return }
        do {
            try fm.createDirectory(at: url, withIntermediateDirectories: true)
        } catch {
            // Every dependent store degrades gracefully on write failure, so this is the one
            // place a broken support dir is visible at all — vocabulary and speaker persistence
            // silently stops working without it.
            Logger.log("SupportDir", "FAILED to create support directory at \(url.path): \(error)")
        }
    }
}
