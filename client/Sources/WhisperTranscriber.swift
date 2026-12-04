@preconcurrency import AVFoundation
import Dispatch
import Foundation
import MLX
import MLXAudioSTT
import BetterVoiceCore

/// OpenAI Whisper (large-v3 or large-v3-turbo) on MLX, in-process, loading the weights in place from
/// the folder oMLX uses. One instance per `SpeechEngineKind`.
///
/// ## Why this is an actor with its own queue
/// `WhisperModel.generate` is synchronous: it blocks its thread for the whole call (seconds to
/// minutes). Run on the main actor it would freeze the UI; run on the cooperative pool it would
/// occupy one of a handful of threads for a minute. So the actor is pinned to a dedicated serial
/// `DispatchSerialQueue` via `unownedExecutor`: every method of this actor, including the blocking
/// `generate`, runs on that queue's own thread, and callers just `await`. `WhisperModel` is not
/// `Sendable`; being actor-owned on a single queue is what makes holding it sound. Between blocks of
/// a long file the actor yields, so a dictation (or an `unload()`) waits for at most one block, not
/// the whole file.
///
/// ## Boost terms
/// `boostTerms` is ignored. `VocabularyBooster` rescoring works from Parakeet's per-token timings, which
/// Whisper does not produce (it has segment spans only), and the library offers no initial prompt to
/// bias the decoder either. Vocabulary *replacements* (exact find-and-replace after transcription) still
/// apply downstream; only the acoustic boost is Parakeet-only, and Settings says so.
///
/// ## What the library does and does not give us (measured; see spike 001)
/// Segment-level timestamps only, and only for audio longer than 30 s (shorter input comes back as
/// ONE segment spanning the clip); no temperature fallback, compression-ratio or no-speech guards;
/// `language: nil` does not auto-detect. This type compensates for each: long files are driven in
/// blocks (see `AudioBlockPlanner`), repetition loops are detected and re-run
/// (`RepetitionLoopDetector`), a trailing segment over digital silence is dropped, an untimed short
/// clip gets its span trimmed to where the sound is, and a language is always named.
///
/// ## Live preview
/// `supportsLivePreview` is decided per model from a measurement of a 12 s window (the preview's
/// window) through the in-memory path on the development machine (M5 Max): see the property.
actor WhisperTranscriber: SpeechEngine {

    static let turbo = WhisperTranscriber(kind: .whisperLargeV3Turbo)
    static let largeV3 = WhisperTranscriber(kind: .whisperLargeV3)

    nonisolated let kind: SpeechEngineKind
    nonisolated var engineID: String { kind.rawValue }
    nonisolated var activity: String? { nil }

    /// Decided from a measurement of the preview's own 12 s window through `transcribe(audio:)` (48 kHz
    /// Int16 stereo in, model loaded, median of 8 passes, release build, M5 Max, with other work
    /// running on the machine at the time): **turbo 161 ms, large-v3 504 ms**. (An earlier, quieter
    /// measurement by the spike gave 79 ms and 180 ms for 10 s.) The preview re-runs every 600 ms and
    /// a pass occupies this actor, so the final transcription waits behind a pass in flight. Turbo
    /// uses about a quarter of the interval and delays the final pass by at most ~160 ms: previewing.
    /// Large-v3 would run almost back to back (84% of the interval) and could hold the final pass for
    /// half a second: no preview.
    nonisolated var supportsLivePreview: Bool { Self.previewWindowSupported(kind) }

    nonisolated var supportedLanguages: [(code: String, name: String)] { Self.languages }

    private let queue: DispatchSerialQueue
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private var model: WhisperModel?
    /// In-flight load shared by concurrent callers (a launch warm-up racing a first dictation would
    /// otherwise map 3 GB of weights twice). `Task<Void, Error>` because `WhisperModel` is not
    /// `Sendable` and so cannot be a task's result; the task stores it on the actor itself.
    private var loading: Task<Void, Error>?
    /// Bumped by `unload()` so a load that finishes afterwards does not resurrect the model.
    private var generation = 0

    /// Target block length for files; a bench knob (`--block-seconds`), otherwise the planner default.
    private var blockTargetSeconds = AudioBlockPlanner.defaultTargetSeconds

    /// What the last transcription did beyond transcribing: loop-guard events, a dropped silent
    /// tail, timings. For the bench and for logs; not part of the seam.
    private(set) var lastReport = WhisperRunReport()

    init(kind: SpeechEngineKind) {
        precondition(kind.isWhisper, "WhisperTranscriber needs a Whisper kind")
        self.kind = kind
        self.queue = DispatchSerialQueue(label: "com.baselinemakes.bettervoice.whisper.\(kind.rawValue)", qos: .userInitiated)
    }

    // MARK: - State

    var isReady: Bool { model != nil }

    /// `.installed` when the model folder is loadable, `.notInstalled` otherwise. There is no
    /// download, so `.downloading` and `.failed` never occur: "not installed" means somebody has not
    /// put the files in the models folder yet.
    var phase: AsrModelPhase {
        get async {
            await WhisperModels.currentLocation(for: kind).isLoadable ? .installed : .notInstalled
        }
    }

    func setBlockTargetSeconds(_ seconds: TimeInterval) {
        blockTargetSeconds = max(5, seconds)
    }

    // MARK: - Prepare / unload

    /// Load the model from its folder. Idempotent and single-flight. Throws `.modelUnavailable`
    /// naming every folder searched when none is loadable. `progress` is unused: loading from disk
    /// takes well under a second once the files are in the page cache.
    func prepare(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        _ = try await loadedModel()
    }

    /// Drop the model and give MLX's GPU buffer cache back, which is what actually returns the
    /// memory: the weights live in MLX buffers, and MLX keeps freed buffers cached for reuse until
    /// told otherwise. A transcription already running keeps its own reference and finishes; the
    /// memory is released when it ends (see `finishRun`).
    func unload() async {
        generation += 1
        loading?.cancel()
        loading = nil
        model = nil
        Memory.clearCache()
        Logger.log("ASR", "\(kind.displayName) unloaded")
    }

    private func loadedModel() async throws -> WhisperModel {
        if let model { return model }
        let task = loading ?? Task { try await self.load() }
        loading = task
        do {
            try await task.value
        } catch is CancellationError {
            throw CancellationError()
        } catch let error as TranscriptionError {
            if loading == task { loading = nil }
            throw error
        } catch {
            if loading == task { loading = nil }
            throw TranscriptionError.modelUnavailable("\(error)")
        }
        if loading == task { loading = nil }
        guard let model else { throw TranscriptionError.modelUnavailable("\(kind.displayName) was unloaded while loading") }
        return model
    }

    private func load() async throws {
        let location = await WhisperModels.currentLocation(for: kind)
        guard let path = location.path else {
            throw TranscriptionError.modelUnavailable(
                "\(kind.displayName) is not installed. Looked in: \(location.searchedDescription)"
            )
        }
        let started = CFAbsoluteTimeGetCurrent()
        let startGeneration = generation
        let loaded = try await WhisperModel.fromDirectory(URL(fileURLWithPath: path, isDirectory: true))
        guard startGeneration == generation else { throw CancellationError() }
        model = loaded
        Logger.log("ASR", "\(kind.displayName) loaded from \(path) in \(String(format: "%.2f", CFAbsoluteTimeGetCurrent() - started)) s")
    }

    // MARK: - Transcribe

    func transcribe(
        fileURL: URL,
        locale: Locale? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Transcript {
        let model = try await loadedModel()
        defer { finishRun() }
        let decodeStarted = CFAbsoluteTimeGetCurrent()
        let samples = try WhisperAudio.samples(fromFile: fileURL)
        let decodeSeconds = CFAbsoluteTimeGetCurrent() - decodeStarted
        let transcript = try await transcribe(samples: samples, model: model, locale: locale, progress: progress)
        lastReport.decodeSeconds = decodeSeconds
        return transcript
    }

    /// The dictation path: an in-memory capture, no file. Runs the same pipeline as a file, which for
    /// anything under ~6 minutes is one block.
    func transcribe(
        audio: CapturedAudio,
        locale: Locale? = nil,
        boostTerms: [VocabularyBoostTerms.Term] = []
    ) async throws -> Transcript {
        let model = try await loadedModel()
        defer { finishRun() }
        let samples = try WhisperAudio.samples(from: audio.buffer)
        return try await transcribe(samples: samples, model: model, locale: locale, progress: nil)
    }

    /// If the engine was unloaded while this run held the model, the weights are still alive until
    /// the run's reference drops; clear the cache once it has, so unloading is not silently deferred
    /// to the next transcription.
    private func finishRun() {
        if model == nil { Memory.clearCache() }
    }

    // MARK: - Pipeline

    private func transcribe(
        samples: [Float],
        model: WhisperModel,
        locale: Locale?,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> Transcript {
        let language = WhisperLanguage.resolve(
            explicit: locale?.language.languageCode?.identifier,
            preferred: Locale.preferredLanguages
        )
        let rate = WhisperAudio.sampleRate
        let duration = Double(samples.count) / Double(rate)
        var report = WhisperRunReport(language: language, audioSeconds: duration)
        let started = CFAbsoluteTimeGetCurrent()

        let blocks = AudioBlockPlanner.plan(samples: samples, sampleRate: rate, targetSeconds: blockTargetSeconds)
        report.blocks = blocks.count
        var segments: [TimedSegment] = []

        do {
            for (index, block) in blocks.enumerated() {
                try Task.checkCancellation()
                let blockStarted = CFAbsoluteTimeGetCurrent()
                var blockSegments = try generate(model, samples, block, language: language)
                report.blockSeconds.append(CFAbsoluteTimeGetCurrent() - blockStarted)
                try Task.checkCancellation()

                let repaired = repairLoops(in: blockSegments, model: model, samples: samples, language: language, report: &report)
                blockSegments = repaired
                segments.append(contentsOf: blockSegments)

                report.blocksDone = index + 1
                progress?(Double(index + 1) / Double(blocks.count))
                // Let a waiting dictation or an unload run between blocks. Cheap when nothing waits.
                await Task.yield()
            }
        } catch is CancellationError {
            report.cancelled = true
            report.wallSeconds = CFAbsoluteTimeGetCurrent() - started
            lastReport = report
            throw CancellationError()
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.engineFailure("\(error)")
        }

        dropSilentTail(&segments, samples: samples, report: &report)

        let phrases = WhisperPhrases.phrases(from: segments)
        let text = segments
            .map { $0.text.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        report.segments = segments.count
        report.phrases = phrases.count
        report.wallSeconds = CFAbsoluteTimeGetCurrent() - started
        lastReport = report

        return Transcript(
            text: text,
            phrases: phrases,
            words: [],   // Whisper gives no word times, and none are invented.
            audioDuration: duration,
            engineID: engineID
        )
    }

    /// One `generate` call over `samples[range]`; segment times are absolute (offset by the block start).
    ///
    /// Throws `CancellationError` if the task was cancelled, because the library answers cancellation
    /// with a normal return and a partial result, which must not be mistaken for a finished block.
    private func generate(
        _ model: WhisperModel,
        _ samples: [Float],
        _ range: Range<Int>,
        language: String
    ) throws -> [TimedSegment] {
        let rate = Double(WhisperAudio.sampleRate)
        let offset = Double(range.lowerBound) / rate
        let audio = MLXArray(Array(samples[range]))
        let output = model.generate(
            audio: audio,
            generationParameters: STTGenerateParameters(maxTokens: 448, temperature: 0, language: language)
        )
        if Task.isCancelled { throw CancellationError() }

        var result: [TimedSegment] = (output.segments ?? []).compactMap { raw in
            guard let text = raw["text"] as? String,
                  !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            let start = (raw["start"] as? Double) ?? 0
            let end = (raw["end"] as? Double) ?? start
            // The last window is padded to 30 s, so Whisper can place a segment's end past the end
            // of the audio; clamp to the block.
            let blockEnd = offset + Double(range.count) / rate
            let from = min(offset + start, blockEnd)
            return TimedSegment(text: text, start: from, end: min(max(from, offset + end), blockEnd))
        }
        if result.isEmpty {
            // Nothing segmented. Take the text as one segment over the block rather than lose it.
            let text = output.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty {
                result = [TimedSegment(text: text, start: offset, end: offset + Double(range.count) / rate)]
            }
        }

        // Audio of 30 s or less comes back as ONE segment spanning the whole clip, leading and
        // trailing silence included. Trim its span to where the sound is, so a short import's single
        // phrase is not attributed over silence it does not contain.
        if range.count <= WhisperLimits.untimedSamples, result.count == 1,
           let voiced = AudioBlockPlanner.voicedSpan(
               in: samples, range: range, sampleRate: WhisperAudio.sampleRate
           ) {
            let only = result[0]
            result = [TimedSegment(text: only.text, start: max(only.start, voiced.lowerBound), end: min(only.end, voiced.upperBound))]
        }
        return result
    }

    // MARK: - Loop guard

    /// Re-transcribe each repetition loop in `segments` as an isolated, slightly padded clip, and use
    /// the result only if it no longer loops. Otherwise the original stands. Every detection and its
    /// outcome is logged with times.
    ///
    /// The loop is a decoder state, not a property of the audio: the same 30 s re-run on its own
    /// (different window alignment, no carried-over tokens) normally comes out clean, which is why
    /// re-running is enough and no sampling-temperature fallback is needed.
    private func repairLoops(
        in segments: [TimedSegment],
        model: WhisperModel,
        samples: [Float],
        language: String,
        report: inout WhisperRunReport
    ) -> [TimedSegment] {
        let spans = RepetitionLoopDetector.loopSpans(in: segments)
        guard !spans.isEmpty else { return segments }

        let rate = Double(WhisperAudio.sampleRate)
        let total = Double(samples.count) / rate
        var result = segments
        // Work from the back so earlier indices stay valid as ranges are replaced.
        for span in spans.reversed() {
            let spanStart = segments[span.indices.lowerBound].start
            let spanEnd = segments[span.indices.upperBound - 1].end
            let sample = Self.excerpt(segments[span.indices.lowerBound].text)
            var event = WhisperRunReport.LoopEvent(start: spanStart, end: spanEnd, reason: span.reason, sample: sample, outcome: .keptOriginal)
            Logger.log("Whisper", "Loop detected \(Self.clock(spanStart))-\(Self.clock(spanEnd)): \(span.reason): \"\(sample)\"")

            var replacement: [TimedSegment]?
            for pad in [1.0, 3.0] {
                let clipStart = max(0, spanStart - pad)
                let clipEnd = min(total, spanEnd + pad)
                let range = Int(clipStart * rate)..<min(samples.count, Int(clipEnd * rate))
                guard let candidate = try? generate(model, samples, range, language: language) else { break }
                // Keep what falls inside the flagged span; padding exists only so the decoder starts
                // and ends in speech, and its neighbours already have their own segments.
                let inside: [TimedSegment]
                if range.count <= WhisperLimits.untimedSamples, candidate.count == 1 {
                    // Untimed (clip <= 30 s): one segment for the whole clip. Give it the flagged span.
                    inside = [TimedSegment(text: candidate[0].text, start: spanStart, end: spanEnd)]
                } else {
                    inside = candidate.compactMap { seg in
                        let mid = (seg.start + seg.end) / 2
                        guard mid >= spanStart, mid <= spanEnd else { return nil }
                        return TimedSegment(text: seg.text, start: max(seg.start, spanStart), end: min(seg.end, spanEnd))
                    }
                }
                let clean = !inside.isEmpty && RepetitionLoopDetector.loopSpans(in: inside).isEmpty
                if clean {
                    // The loop may have started after the real words were already written (with
                    // squeezed timestamps), in which case the re-run says them a second time.
                    let before = result[max(0, span.indices.lowerBound - 8)..<span.indices.lowerBound]
                        .map(\.text).joined(separator: " ")
                    let deduped = RepetitionLoopDetector.droppingRepeatedLead(of: inside, after: before)
                    if deduped.dropped > 0 {
                        Logger.log("Whisper", "Loop re-run repeated \(deduped.dropped) sentence(s) already transcribed just before the span; dropped them")
                    }
                    replacement = deduped.kept
                    event.outcome = .repaired(pad: pad, text: Self.excerpt(deduped.kept.map(\.text).joined(separator: " ")))
                    break
                }
                Logger.log("Whisper", "Loop re-run with \(pad) s padding \(Self.clock(clipStart))-\(Self.clock(clipEnd)) still loops or came back empty")
            }

            if let replacement {
                result.replaceSubrange(span.indices, with: replacement)
                Logger.log("Whisper", "Loop \(Self.clock(spanStart))-\(Self.clock(spanEnd)) repaired by re-running the span: \"\(event.outcomeText)\"")
            } else {
                Logger.log("Whisper", "Loop \(Self.clock(spanStart))-\(Self.clock(spanEnd)) kept: re-runs did not clear it")
            }
            report.loopEvents.insert(event, at: 0)
        }
        return result
    }

    /// Whisper sometimes hallucinates a word ("you", "Thank you.") over the digital silence a file ends
    /// with. A final segment lying entirely over such silence is dropped.
    private func dropSilentTail(_ segments: inout [TimedSegment], samples: [Float], report: inout WhisperRunReport) {
        guard let last = segments.last else { return }
        let rate = Double(WhisperAudio.sampleRate)
        let range = Int(last.start * rate)..<min(samples.count, Int(last.end * rate))
        if AudioBlockPlanner.isDigitalSilence(in: samples, range: range) {
            segments.removeLast()
            report.droppedSilentTail = last
            Logger.log("Whisper", "Dropped final segment over digital silence \(Self.clock(last.start))-\(Self.clock(last.end)): \"\(Self.excerpt(last.text))\"")
        }
    }

    // MARK: - Small things

    private static func clock(_ seconds: TimeInterval) -> String {
        String(format: "%.1fs", seconds)
    }

    private static func excerpt(_ text: String, limit: Int = 70) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        return flat.count > limit ? String(flat.prefix(limit)) + "…" : flat
    }

    private static let languages: [(code: String, name: String)] = WhisperLanguage.supportedCodes
        .map { ($0, Locale.current.localizedString(forLanguageCode: $0) ?? $0) }
        .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }

    /// The preview decision per model. See `supportsLivePreview` and `WhisperRunReport` for how it
    /// was measured; the numbers are in the commit that introduced this engine.
    nonisolated static func previewWindowSupported(_ kind: SpeechEngineKind) -> Bool {
        switch kind {
        case .whisperLargeV3Turbo: return true
        case .whisperLargeV3: return false
        case .parakeet: return false
        }
    }
}

/// Facts about the library that the pipeline leans on.
enum WhisperLimits {
    /// Audio up to this many samples (30 s at 16 kHz) is transcribed as one untimed window.
    static let untimedSamples = 30 * 16_000
}

/// What a transcription did beyond producing text, for the bench and for logs.
struct WhisperRunReport: Sendable {
    struct LoopEvent: Sendable {
        enum Outcome: Sendable {
            case repaired(pad: Double, text: String)
            case keptOriginal
        }
        let start: TimeInterval
        let end: TimeInterval
        let reason: String
        let sample: String
        var outcome: Outcome

        var outcomeText: String {
            switch outcome {
            case .repaired(_, let text): return text.isEmpty ? "(span removed: the real words were already there)" : text
            case .keptOriginal: return "(original kept)"
            }
        }
    }

    var language = ""
    var audioSeconds: TimeInterval = 0
    var blocks = 0
    var blocksDone = 0
    var segments = 0
    var phrases = 0
    var wallSeconds: TimeInterval = 0
    var cancelled = false
    /// Decoding the file to 16 kHz mono, and `generate` time per block (loop-guard re-runs excluded).
    var decodeSeconds: TimeInterval = 0
    var blockSeconds: [TimeInterval] = []
    var loopEvents: [LoopEvent] = []
    var droppedSilentTail: TimedSegment?
}
