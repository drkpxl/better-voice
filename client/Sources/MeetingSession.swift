import AppKit
import Foundation
import UniformTypeIdentifiers
import BetterVoiceCore

/// Where a meeting is in its life: waiting for a file, being processed, showing its transcript, or
/// failed. A flat state machine; `MeetingView` is just a view of it.
enum MeetingStep: Equatable {
    case setup          // choose a file + single/multi speaker
    case processing     // transcribe (+ diarize) with live progress
    case result         // the transcript, with Copy / Save and inline speaker naming
    case failed(String) // unreadable audio / transcription error / no speech (nothing produced)
}

/// The state machine behind the main window: one recording in, one transcript out.
///
/// Two ways in. `begin()` transcribes an audio file the user chose; `beginLiveMeeting` takes the two
/// WAVs (mic + system) that `MeetingCoordinator` just finalized. Both run `ImportPipeline`, then
/// land on `.result`, where the transcript is rendered as Markdown (`TranscriptDocument`) and the
/// remote speakers can be named inline. Renaming a speaker re-renders the document live.
///
/// **Finished work is never held only in memory.** The moment processing completes the Markdown is
/// written to `SupportDir.transcriptsURL`, and rewritten (debounced) whenever a name changes, so
/// closing the window or quitting cannot destroy an hour-long transcript. That is why there are no
/// "discard unsaved?" prompts for a finished transcript; only in-flight processing is guarded.
///
/// **Voice profiles are learned from confirmed names, not keystrokes**: when the user copies, saves
/// or finishes (`commitSpeakerNames`), and only for names that changed since the last learn.
///
/// One `MeetingSession` per recording, owned by `MeetingHost` (not the window, so processing keeps
/// running when the window closes). The host sets `onFinish` to start a fresh session.
@MainActor
@Observable
final class MeetingSession {

    init() {}

    /// Per-speaker draft for the inline naming list.
    struct SpeakerDraft: Identifiable {
        let id: String            // speakerId, e.g. "1"
        let quotes: [String]      // representative turns to help identify the voice
        let suggestedName: String?
        var name: String

        init(id: String, quotes: [String], suggestedName: String?) {
            self.id = id
            self.quotes = quotes
            self.suggestedName = suggestedName
            self.name = suggestedName ?? ""
        }
    }

    // MARK: - Inputs

    var fileURL: URL?
    var speakerMode: SpeakerMode = .multi
    /// What the transcript is named after (a live recording's date, or the imported file's name).
    private(set) var source: TranscriptNaming.Source = .liveRecording

    // MARK: - Progress

    private(set) var step: MeetingStep = .setup {
        didSet { if step != oldValue { onStepChange?(self, step) } }
    }
    /// Called on every step change (the host notifies a user who isn't looking).
    @ObservationIgnored var onStepChange: ((MeetingSession, MeetingStep) -> Void)?
    private(set) var phase: ImportPhase = .transcribing
    private(set) var progress: Double = 0

    // MARK: - Result

    private(set) var result: MeetingResult?
    /// One entry per diarized remote speaker; editing a `name` re-renders `markdown`.
    var speakers: [SpeakerDraft] = [] {
        didSet { if confirmedNames != renderedNames { refreshDocument() } }
    }
    private(set) var title = ""
    /// The whole transcript document. What Copy puts on the clipboard and Save writes.
    private(set) var markdown = ""
    /// The Save panel's starting file name, and the stem of the safety copy's.
    private(set) var defaultFileName = ""
    /// The automatic copy in the Transcripts folder.
    private(set) var safetyCopyURL: URL?
    private(set) var safetyCopyError: String?
    /// Where the user last saved it with Save…, if they have.
    private(set) var savedURL: URL?

    /// Called when the user finishes (Done / Close) so the host starts a fresh session.
    var onFinish: (() -> Void)?

    private let pipeline = ImportPipeline()

    /// The in-flight processing work, so the user can stop it.
    private var workTask: Task<Void, Never>?

    /// Names currently reflected in `markdown`, and names already learned as voice profiles.
    private var renderedNames: [String: String] = [:]
    private var learnedNames: [String: String] = [:]

    private var safetyCopyDirty = false
    private var safetyCopyTask: Task<Void, Never>?

    private func run(_ body: @escaping @MainActor () async -> Void) {
        workTask?.cancel()
        workTask = Task { await body() }
    }

    // MARK: - Start

    /// Transcribe the chosen audio file.
    func begin() {
        guard let fileURL else { return }
        source = .importedFile(name: fileURL.lastPathComponent)
        startProcessing()
        run { await self.runProcessing(fileURL) }
    }

    /// `MeetingCoordinator`'s Stop hand-off for the two-file (mic + system) live capture — see its
    /// doc comment for why a live meeting records mic and system audio as two independently-clocked,
    /// native-rate WAVs instead of one mixed file. Runs each file through `ImportPipeline` and merges
    /// the results, so the mic track is the user and the system track is everyone else.
    ///
    /// Either URL is nil when `MeetingCoordinator` already determined that channel was absent
    /// (denied/failed to start) or effectively silent; processing then covers the other alone. Both
    /// nil never reaches here (the coordinator shows its "no audio was captured" alert instead).
    func beginLiveMeeting(micFileURL: URL?, systemFileURL: URL?) {
        guard let primary = systemFileURL ?? micFileURL else { return }
        fileURL = primary
        speakerMode = .multi
        source = .liveRecording
        startProcessing()
        run { await self.runLiveMeetingProcessing(micFileURL: micFileURL, systemFileURL: systemFileURL) }
    }

    private func startProcessing() {
        step = .processing
        phase = .transcribing
        progress = 0
    }

    // MARK: - Processing

    private func runProcessing(_ fileURL: URL) async {
        do {
            let res = try await pipeline.run(fileURL, speakerMode: speakerMode) { [weak self] phase, frac in
                guard let self else { return }
                self.phase = phase
                self.progress = frac
            }
            guard !Task.isCancelled else { return }
            showResult(res)
        } catch {
            fail(error)
        }
    }

    /// The two-file live path: transcribe+diarize the system file (`.multi` — remote speakers),
    /// transcribe the mic file flat (`.single` — no diarization, since nothing but the local user is
    /// ever on that channel), then merge the two into one chronological timeline via
    /// `mergeSpeakerTimelines` (Core). The mic segments come back already resolvable to the user's
    /// configured name (`SpeakerIds.local`), so naming only ever covers the system file's remote
    /// speakers.
    ///
    /// Both files go through the SAME `pipeline` instance sequentially, never concurrently —
    /// `ImportPipeline.run` resets all of its per-run state at the top of each call, so two
    /// awaited-in-order calls are safe; concurrent calls would not be.
    ///
    /// With no system audio the mic is the whole meeting — typically people in one room — so it is
    /// diarized (`.multi`) like an imported recording instead of being labelled as the user alone.
    private func runLiveMeetingProcessing(micFileURL: URL?, systemFileURL: URL?) async {
        guard let systemFileURL else {
            guard let micFileURL else { return }
            do {
                let res = try await pipeline.run(micFileURL, speakerMode: .multi) { [weak self] phase, frac in
                    guard let self else { return }
                    self.phase = phase
                    self.progress = frac
                }
                guard !Task.isCancelled else { return }
                showResult(MeetingResult(
                    segments: res.segments,
                    duration: res.duration,
                    audioPath: micFileURL.path,
                    date: Self.creationDate(of: micFileURL) ?? res.date,
                    engineID: res.engineID
                ))
            } catch {
                fail(error)
            }
            return
        }
        do {
            let systemResult = try await pipeline.run(systemFileURL, speakerMode: .multi) { [weak self] phase, frac in
                guard let self else { return }
                self.phase = phase
                // Reserve the back half of the progress bar for the mic pass (when there is one)
                // so it doesn't visually complete twice.
                self.progress = micFileURL != nil ? frac * 0.5 : frac
            }

            var mergedSegments = systemResult.segments
            if let micFileURL {
                let micResult = try await pipeline.run(micFileURL, speakerMode: .single) { [weak self] phase, frac in
                    guard let self else { return }
                    self.phase = phase
                    self.progress = 0.5 + frac * 0.5
                }
                mergedSegments = mergeSpeakerTimelines(localSegments: micResult.segments, remoteSegments: systemResult.segments)
            }

            let merged = MeetingResult(
                segments: mergedSegments,
                // Duration comes from the system channel. If the mic ran materially longer (e.g.
                // system-audio capture was silently denied mid-meeting while the mic kept going),
                // this under-counts — acceptable: the merged segments still carry the true tail.
                duration: systemResult.duration,
                audioPath: systemFileURL.path,
                // When the recording STARTED, not when processing finished: the capturer creates
                // the file on its first buffer. Processing can trail a long meeting by minutes.
                date: Self.creationDate(of: systemFileURL) ?? systemResult.date,
                engineID: systemResult.engineID
            )
            guard !Task.isCancelled else { return }
            showResult(merged)
        } catch {
            fail(error)
        }
    }

    private static func creationDate(of url: URL) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: url.path))?[.creationDate] as? Date
    }

    private func fail(_ error: Error) {
        // `cancel()` already moved the session on; a stage that threw because of it isn't a failure.
        guard !Task.isCancelled else { return }
        let msg = (error as? LocalizedError)?.errorDescription ?? "\(error)"
        step = .failed(msg)
    }

    // MARK: - Result

    private func showResult(_ res: MeetingResult) {
        guard res.segments.contains(where: { !$0.text.isEmpty }) else {
            // A transcript with nothing in it is not a result; say so rather than offering to
            // copy and save an empty document.
            Logger.log("Meeting", "Processing produced no text; reporting failure")
            step = .failed(t("No speech was found in that recording."))
            return
        }
        result = res

        // Speaker drafts (multi only). Imports have no local "me" speaker, but filter for safety.
        if speakerMode == .multi {
            let ids = orderedUniqueSpeakerIds(res.segments).filter { $0 != SpeakerIds.local }
            let quotes = sampleQuotes(res.segments)
            let embeddings = speakerEmbeddings(from: res.segments).filter { $0.key != SpeakerIds.local }
            let suggested = SpeakerStore.shared.suggestions(for: embeddings)
            speakers = ids.map { SpeakerDraft(id: $0, quotes: quotes[$0] ?? [], suggestedName: suggested[$0]) }
        } else {
            speakers = []
        }

        // Render before the step flips so the result screen never appears empty, and write the
        // safety copy at once, not after the debounce.
        refreshDocument(writeNow: true)
        step = .result
    }

    /// Names the user has settled on: trimmed, non-empty entries only.
    private var confirmedNames: [String: String] {
        var names: [String: String] = [:]
        for speaker in speakers {
            let name = speaker.name.trimmingCharacters(in: .whitespacesAndNewlines)
            if !name.isEmpty { names[speaker.id] = name }
        }
        return names
    }

    /// Re-render the Markdown with the current names and queue the safety copy.
    private func refreshDocument(writeNow: Bool = false) {
        guard let result else { return }
        let names = confirmedNames
        let rendered = TranscriptDocument.render(
            result: result,
            source: source,
            speakerNames: names,
            speakerCount: TranscriptDocument.speakerCount(for: result, speakerMode: speakerMode)
        )
        renderedNames = names
        title = rendered.title
        markdown = rendered.markdown
        if defaultFileName.isEmpty {
            defaultFileName = TranscriptNaming.fileName(for: source, date: result.date)
        }
        safetyCopyDirty = true
        if writeNow {
            flushSafetyCopy()
        } else {
            scheduleSafetyCopy()
        }
    }

    // MARK: - Safety copy

    private func scheduleSafetyCopy() {
        safetyCopyTask?.cancel()
        safetyCopyTask = Task { [weak self] in
            // Names are typed a key at a time; one write after the typing pauses is plenty.
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flushSafetyCopy()
        }
    }

    /// Write the safety copy now if it's out of date. Also called before copying, saving,
    /// finishing, replacing the session, and quitting, so nothing waits on the debounce.
    func flushSafetyCopy() {
        safetyCopyTask?.cancel()
        safetyCopyTask = nil
        guard safetyCopyDirty, !markdown.isEmpty else { return }
        safetyCopyDirty = false

        let dir = SupportDir.ensureTranscriptsExists()
        let url: URL
        if let existing = safetyCopyURL {
            url = existing
        } else {
            // Fixed on first write, and never an earlier transcript's file: two recordings that
            // share a minute and a source name must not overwrite each other.
            let name = TranscriptNaming.uniqueFileName(defaultFileName) { candidate in
                FileManager.default.fileExists(atPath: dir.appendingPathComponent(candidate).path)
            }
            url = dir.appendingPathComponent(name)
        }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
            safetyCopyURL = url
            safetyCopyError = nil
        } catch {
            safetyCopyDirty = true
            safetyCopyError = error.localizedDescription
            Logger.log("Meeting", "Couldn't write the transcript copy to \(url.path): \(error)")
        }
    }

    // MARK: - Naming

    /// Learn/refresh voice profiles from the names now in the fields. Only names that changed since
    /// the last call are learned, so copying twice doesn't weight one meeting twice. A name the user
    /// accepted unchanged from a suggestion counts as confirmed: that is the point of the suggestion.
    func commitSpeakerNames() {
        guard let result else { return }
        let names = confirmedNames
        let fresh = names.filter { learnedNames[$0.key] != $0.value }
        guard !fresh.isEmpty else { return }
        let embeddings = speakerEmbeddings(from: result.segments).filter { $0.key != SpeakerIds.local }
        SpeakerStore.shared.learn(names: fresh, embeddings: embeddings)
        learnedNames.merge(fresh) { _, new in new }
    }

    // MARK: - Actions on the result

    /// The whole Markdown to the clipboard.
    func copyMarkdown() {
        commitSpeakerNames()
        flushSafetyCopy()
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(markdown, forType: .string)
    }

    /// Ask where to save, then write the Markdown there. Starts in the directory last used.
    /// Returns the URL written, or nil if the user cancelled or the write failed (which is shown).
    @discardableResult
    func saveWithPanel() -> URL? {
        commitSpeakerNames()
        flushSafetyCopy()

        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = defaultFileName
        panel.canCreateDirectories = true
        if let last = RuntimeConfig.shared.lastTranscriptSaveDirectory,
           FileManager.default.fileExists(atPath: last.path) {
            panel.directoryURL = last
        }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do {
            try markdown.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            Logger.log("Meeting", "Save failed for \(url.path): \(error)")
            NSAlert(error: error).runModal()
            return nil
        }
        RuntimeConfig.shared.setLastTranscriptSaveDirectory(url.deletingLastPathComponent())
        savedURL = url
        Logger.log("Meeting", "Saved transcript to \(url.path)")
        return url
    }

    // MARK: - Lifecycle

    /// True while there is work in flight that quitting would lose — the quit check asks first.
    /// A finished transcript is not in this set: it is already on disk.
    var hasWorkInFlight: Bool { step == .processing }

    /// Stop is offered while processing.
    var canCancel: Bool { step == .processing }

    /// Stop processing and start over. The engine stage already running finishes in the background
    /// (FluidAudio calls aren't interruptible), but nothing after it runs and nothing is written.
    func cancel() {
        guard canCancel else { return }
        Logger.log("Meeting", "Cancelled by user during \(step)")
        workTask?.cancel()
        workTask = nil
        finish()
    }

    /// Settle everything the session owes before it goes away: voice profiles and the on-disk copy.
    /// The host calls this when it replaces the session; the app calls it on quit.
    func prepareToClose() {
        commitSpeakerNames()
        flushSafetyCopy()
    }

    /// Finish (Done / Close); the host starts a fresh session.
    func finish() {
        prepareToClose()
        onFinish?()
    }
}
