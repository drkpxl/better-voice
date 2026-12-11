@preconcurrency import AVFoundation
import Dispatch
import Foundation
import MLX
import MLXAudioSTT
import BetterVoiceCore

/// Cohere Transcribe 2 Nano (450M, 8-bit, ~0.56 GB) on MLX, in-process: the app's speech engine.
///
/// The model downloads once on first launch from Hugging Face, pinned to a tested commit
/// (`CohereModelDownloader`, `ModelManifest`); `AsrModelStore` owns the download's state, which the
/// menu bar, onboarding and the dictation gate read through `phase`. There is no model setting.
/// Dev builds and runs outside a bundle (`swift run`, the bench) use the same folder under the
/// oMLX or ~/models roots when present, so development never needs the download.
///
/// ## Why this is an actor with its own queue
/// `CohereTranscribe2Model.generate` is synchronous and blocks its thread for the whole call. The
/// actor is pinned to a dedicated serial `DispatchSerialQueue` via `unownedExecutor`, so every
/// method, including the blocking `generate`, runs on that queue's thread and callers just `await`.
/// The model is not `Sendable`; being actor-owned on one queue is what makes holding it sound.
/// Long files are driven in blocks (`AudioBlockPlanner`) and the actor yields between them, so a
/// dictation or the live preview waits for at most one block of a meeting, not the whole file.
///
/// ## Modes
/// Dictation (`transcribe(audio:)`) asks for Cohere's *clean* transcript: fillers and false starts
/// removed, which is what you want inserted into a document. Meetings and imports (`transcribe(fileURL:)`)
/// ask for *verbatim*, which keeps the speaker's own words, fillers included, for an honest record.
///
/// ## Timings
/// Every pass requests word timestamps (two small alignment heads, CTC plus a boundary head), so
/// `Transcript.words` is real and phrases come from `PhraseSegmentation`, the same contract
/// diarization aligns on. The live preview skips them (`previewText`) because it only needs text.
actor CohereTranscriber: SpeechEngine {

    static let shared = CohereTranscriber()

    nonisolated var engineID: String { SpeechEngineKind.cohereNano.rawValue }
    nonisolated var activity: String? { downloader.activity }
    /// A 20 s utterance window decodes in well under 200 ms on Apple silicon, so the preview can
    /// re-run on every pause without queueing passes behind each other.
    nonisolated var supportsLivePreview: Bool { true }
    nonisolated var supportedLanguages: [(code: String, name: String)] { Self.languages }

    private let queue = DispatchSerialQueue(label: "com.baselinemakes.bettervoice.cohere", qos: .userInitiated)
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }

    private let downloader: CohereModelDownloader
    private let store: AsrModelStore

    init(downloader: CohereModelDownloader = CohereModelDownloader()) {
        self.downloader = downloader
        self.store = AsrModelStore(downloader: downloader)
    }

    private var model: CohereTranscribe2Model?
    /// In-flight load shared by concurrent callers (launch warm-up racing a first dictation).
    private var loading: Task<Void, Error>?
    /// Bumped by `unload()` so a load that finishes afterwards does not resurrect the model.
    private var generation = 0

    /// Target block length for files. Cohere cuts its own 35 s chunks inside each block; blocks
    /// exist for progress, cancellation and yielding to dictation.
    private var blockTargetSeconds: TimeInterval = 120

    private(set) var lastReport = CohereRunReport()

    // MARK: - State

    var isReady: Bool { model != nil }

    var phase: AsrModelPhase {
        get async { CohereModel.developmentDirectory() != nil ? .installed : await store.phase }
    }

    func setBlockTargetSeconds(_ seconds: TimeInterval) {
        blockTargetSeconds = max(10, seconds)
    }

    // MARK: - Prepare / unload

    /// Download the model if it is not on disk yet (about 570 MB, once), then load it. Idempotent
    /// and single-flighted by `AsrModelStore`, so the launch warm-up and a first use share one fetch.
    func prepare(progress: (@Sendable (Double) -> Void)? = nil) async throws {
        if CohereModel.developmentDirectory() == nil {
            let poller = progress.map { progress in
                Task { [store] in
                    while !Task.isCancelled {
                        if case .downloading(let fraction) = await store.phase { progress(fraction) }
                        try? await Task.sleep(for: .milliseconds(200))
                    }
                }
            }
            defer { poller?.cancel() }
            try await store.prepare()
        }
        _ = try await loadedModel()
    }

    func unload() async {
        generation += 1
        loading?.cancel()
        loading = nil
        model = nil
        Memory.clearCache()
        Logger.log("ASR", "Cohere Transcribe 2 Nano unloaded")
    }

    private func loadedModel() async throws -> CohereTranscribe2Model {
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
        guard let model else { throw TranscriptionError.modelUnavailable("Cohere Transcribe 2 was unloaded while loading") }
        return model
    }

    private func load() async throws {
        guard let directory = CohereModel.directory() else {
            throw TranscriptionError.modelUnavailable(
                "The speech model is missing. Looked in: \(CohereModel.searched.map(\.path).joined(separator: ", "))"
            )
        }
        let started = CFAbsoluteTimeGetCurrent()
        let startGeneration = generation
        let loaded = try await CohereTranscribe2Model.fromModelDirectory(directory)
        guard startGeneration == generation else { throw CancellationError() }
        model = loaded
        Logger.log("ASR", "Cohere Transcribe 2 Nano loaded from \(directory.path) in \(String(format: "%.2f", CFAbsoluteTimeGetCurrent() - started)) s")
    }

    // MARK: - Transcribe (the seam)

    func transcribe(
        fileURL: URL,
        locale: Locale? = nil,
        progress: (@Sendable (Double) -> Void)? = nil
    ) async throws -> Transcript {
        let model = try await loadedModel()
        defer { finishRun() }
        let decodeStarted = CFAbsoluteTimeGetCurrent()
        let samples = try SpeechAudio.samples(fromFile: fileURL)
        let decodeSeconds = CFAbsoluteTimeGetCurrent() - decodeStarted
        let transcript = try await transcribe(samples: samples, model: model, locale: locale, mode: .verbatim, progress: progress)
        lastReport.decodeSeconds = decodeSeconds
        return transcript
    }

    func transcribe(
        audio: CapturedAudio,
        locale: Locale? = nil
    ) async throws -> Transcript {
        let model = try await loadedModel()
        defer { finishRun() }
        let samples = try SpeechAudio.samples(from: audio.buffer)
        return try await transcribe(samples: samples, model: model, locale: locale, mode: .clean, progress: nil)
    }

    /// The live preview's pass: 16 kHz mono samples in, clean text out, no word timings. One call,
    /// no blocking into blocks: the preview never hands over more than its utterance cap.
    func previewText(samples: [Float], locale: Locale?) async throws -> String {
        let model = try await loadedModel()
        defer { finishRun() }
        guard samples.count >= CohereLimits.minimumSamples else { return "" }
        let language = CohereLanguage.resolve(explicit: locale?.language.languageCode?.identifier,
                                              preferred: Locale.preferredLanguages)
        let output = try model.generate(
            audio: MLXArray(samples),
            generationParameters: STTGenerateParameters(maxTokens: CohereLimits.maxTokensPerChunk, temperature: 0, language: language),
            options: CohereTranscribe2Options(transcriptMode: .clean, wordTimestamps: false)
        )
        return output.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func finishRun() {
        if model == nil { Memory.clearCache() }
    }

    // MARK: - Pipeline

    private func transcribe(
        samples: [Float],
        model: CohereTranscribe2Model,
        locale: Locale?,
        mode: CohereTranscribe2Options.TranscriptMode,
        progress: (@Sendable (Double) -> Void)?
    ) async throws -> Transcript {
        let language = CohereLanguage.resolve(explicit: locale?.language.languageCode?.identifier,
                                              preferred: Locale.preferredLanguages)
        let rate = SpeechAudio.sampleRate
        let duration = Double(samples.count) / Double(rate)
        var report = CohereRunReport(language: language, mode: mode.rawValue, audioSeconds: duration)
        let started = CFAbsoluteTimeGetCurrent()

        let blocks = AudioBlockPlanner.plan(samples: samples, sampleRate: rate, targetSeconds: blockTargetSeconds)
        report.blocks = blocks.count
        var words: [TimedWord] = []
        var fallbackPhrases: [Phrase] = []
        var texts: [String] = []

        do {
            for (index, block) in blocks.enumerated() {
                try Task.checkCancellation()
                let blockStarted = CFAbsoluteTimeGetCurrent()
                if AudioBlockPlanner.isQuiet(in: samples, range: block) {
                    // Nothing but room tone: a decoder fed silence invents words ("Thank you.").
                    report.skippedQuietBlocks += 1
                } else {
                    let result = try generate(model, samples, block, language: language, mode: mode)
                    if !result.text.isEmpty { texts.append(result.text) }
                    words.append(contentsOf: result.words)
                    fallbackPhrases.append(contentsOf: result.untimed)
                }
                report.blockSeconds.append(CFAbsoluteTimeGetCurrent() - blockStarted)
                progress?(Double(index + 1) / Double(blocks.count))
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

        var phrases = PhraseSegmentation.phrases(from: words)
        if !fallbackPhrases.isEmpty {
            phrases = (phrases + fallbackPhrases).sorted { $0.start < $1.start }
        }
        report.words = words.count
        report.phrases = phrases.count
        report.wallSeconds = CFAbsoluteTimeGetCurrent() - started
        lastReport = report

        return Transcript(
            text: PhraseSegmentation.joinPhraseTexts(texts),
            phrases: phrases,
            words: words,
            audioDuration: duration,
            engineID: engineID
        )
    }

    private struct BlockResult {
        var text: String
        var words: [TimedWord]
        /// Chunks whose words could not be aligned: kept as one phrase over the chunk, not lost.
        var untimed: [Phrase]
    }

    /// One `generate` over `samples[range]`, word times made absolute. Falls back to an untimed pass
    /// if alignment throws (the library refuses impossible alignments rather than guessing).
    private func generate(
        _ model: CohereTranscribe2Model,
        _ samples: [Float],
        _ range: Range<Int>,
        language: String,
        mode: CohereTranscribe2Options.TranscriptMode
    ) throws -> BlockResult {
        let rate = Double(SpeechAudio.sampleRate)
        let offset = Double(range.lowerBound) / rate
        let audio = MLXArray(Array(samples[range]))
        let parameters = STTGenerateParameters(maxTokens: CohereLimits.maxTokensPerChunk, temperature: 0, language: language)
        let output: STTOutput
        do {
            output = try model.generate(audio: audio, generationParameters: parameters,
                                        options: CohereTranscribe2Options(transcriptMode: mode, wordTimestamps: true))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Logger.log("Cohere", "Word alignment failed at \(String(format: "%.1f", offset)) s (\(error)); retrying without timings")
            output = try model.generate(audio: audio, generationParameters: parameters,
                                        options: CohereTranscribe2Options(transcriptMode: mode, wordTimestamps: false))
        }
        if Task.isCancelled { throw CancellationError() }

        var result = BlockResult(text: output.text.trimmingCharacters(in: .whitespacesAndNewlines), words: [], untimed: [])
        let blockEnd = offset + Double(range.count) / rate
        for segment in output.segments ?? [] {
            let segText = ((segment["text"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !segText.isEmpty else { continue }
            let rawWords = segment["words"] as? [[String: Any]] ?? []
            let timed: [TimedWord] = rawWords.compactMap { raw in
                guard let text = (raw["text"] as? String) ?? (raw["word"] as? String) else { return nil }
                let start = Self.double(raw["start"]) ?? 0
                let end = Self.double(raw["end"]) ?? start
                let from = min(offset + start, blockEnd)
                return TimedWord(text: text, start: from, end: min(max(from, offset + end), blockEnd))
            }
            if timed.isEmpty {
                let start = offset + (Self.double(segment["start"]) ?? 0)
                let end = offset + (Self.double(segment["end"]) ?? 0)
                result.untimed.append(Phrase(text: segText, start: min(start, blockEnd), end: min(max(start, end), blockEnd)))
            } else {
                result.words.append(contentsOf: timed)
            }
        }
        return result
    }

    private static func double(_ value: Any?) -> Double? {
        switch value {
        case let d as Double: return d
        case let f as Float: return Double(f)
        case let n as NSNumber: return n.doubleValue
        default: return nil
        }
    }

    private static let languages: [(code: String, name: String)] = CohereLanguage.supportedCodes
        .map { ($0, Locale.current.localizedString(forLanguageCode: $0) ?? $0) }
        .sorted { $0.name.localizedCompare($1.name) == .orderedAscending }
}

enum CohereLimits {
    /// Per 35 s chunk. Fast speech runs ~4 words/s, so ~200 tokens; 448 leaves room without letting
    /// a runaway decode spin for long.
    static let maxTokensPerChunk = 448
    /// Below a quarter second there is nothing to transcribe.
    static let minimumSamples = 4_000
}

/// Where the model is: the downloaded install, or for development a local copy of the same folder.
enum CohereModel {
    static let manifest = ModelManifest.cohereTranscribe2Nano
    static var folderName: String { manifest.folderName }
    static var installDirectory: URL { CohereModelDownloader.defaultModelsRoot.appendingPathComponent(folderName) }

    /// Local copies for development: dev-channel bundles and runs outside a bundle only, so a release
    /// install always runs the pinned download. `BV_FORCE_MODEL_DOWNLOAD=1` turns them off to test
    /// the first-run download on a machine that has them.
    static var developmentCandidates: [URL] {
        let id = Bundle.main.bundleIdentifier
        let isDevelopment = id == nil || id!.hasSuffix(".dev") || Bundle.main.bundleURL.pathExtension != "app"
        guard isDevelopment, ProcessInfo.processInfo.environment["BV_FORCE_MODEL_DOWNLOAD"] != "1" else { return [] }
        let home = FileManager.default.homeDirectoryForCurrentUser
        return [
            home.appendingPathComponent(".omlx/models/mlx-community").appendingPathComponent(folderName),
            home.appendingPathComponent("models/llm/mlx-community").appendingPathComponent(folderName),
        ]
    }

    static var searched: [URL] { [installDirectory] + developmentCandidates }

    static func developmentDirectory() -> URL? {
        developmentCandidates.first { url in
            let fm = FileManager.default
            return fm.fileExists(atPath: url.appendingPathComponent("config.json").path)
                && fm.fileExists(atPath: url.appendingPathComponent("model.safetensors").path)
                && fm.fileExists(atPath: url.appendingPathComponent("tokenizer.json").path)
        }
    }

    static func directory() -> URL? {
        if CohereModelDownloader.isInstalled(manifest, at: installDirectory) { return installDirectory }
        return developmentDirectory()
    }
}

/// Which language to name. Cohere's `auto` works but can mis-detect a two-word dictation, so a
/// language is always named: the user's choice when Cohere knows it, else their first preferred
/// language Cohere knows, else English.
enum CohereLanguage {
    static let supportedCodes = CohereTranscribe2Model.languages

    static func resolve(explicit: String?, preferred: [String]) -> String {
        if let explicit, supportedCodes.contains(explicit) { return explicit }
        for identifier in preferred {
            let code = Locale(identifier: identifier).language.languageCode?.identifier ?? identifier
            if supportedCodes.contains(code) { return code }
        }
        return "en"
    }
}

struct CohereRunReport: Sendable {
    var language = ""
    var mode = ""
    var audioSeconds: TimeInterval = 0
    var blocks = 0
    var skippedQuietBlocks = 0
    var words = 0
    var phrases = 0
    var wallSeconds: TimeInterval = 0
    var decodeSeconds: TimeInterval = 0
    var blockSeconds: [TimeInterval] = []
    var cancelled = false
}
