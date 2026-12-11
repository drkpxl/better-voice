import AVFoundation
import BetterVoiceCore

/// Live transcript shown under the recording HUD while you talk.
///
/// Cohere Transcribe 2 is not a streaming model, but a 20 s window decodes in about 0.1 s, so the
/// preview re-transcribes the whole open utterance on every pause and every ~0.6 s of continued
/// speech (`LiveSegmenter` decides when). Each pass hears more context than the last, so words
/// already shown can change as the sentence completes. That is deliberate: the open utterance is
/// drawn in a lighter style, and once a long pause or the 20 s cap locks it, it turns solid and
/// stops moving.
///
/// Display only. The inserted text still comes from one pass over the whole recording on stop
/// (`VoiceModule.stopAndProcess`), so the preview can never cost accuracy.
@MainActor
final class LiveDictationPreview {
    /// Newest preview: locked text, then the open utterance's current guess. Vocabulary and the
    /// filler pass applied, like the final text.
    var onText: ((_ committed: String, _ provisional: String) -> Void)?

    private static let tick: Duration = .milliseconds(120)

    private var loop: Task<Void, Never>?

    func start(recorder: DictationRecorder) {
        stop()
        guard RuntimeConfig.shared.livePreviewEnabled else { return }
        let engine = CohereTranscriber.shared
        let locale = RuntimeConfig.shared.speechLocale
        loop = Task { [weak self] in
            var segmenter = LiveSegmenter()
            var samples: [Float] = []
            var consumed = 0
            var resampler: MonoResampler?
            var resamplerRate: Double = 0
            var committed: [String] = []
            var provisional = ""

            while !Task.isCancelled {
                try? await Task.sleep(for: Self.tick)
                guard !Task.isCancelled else { return }

                // Pull only buffers captured since the last tick, down to 16 kHz mono.
                let fresh = recorder.buffers(from: consumed)
                guard !fresh.isEmpty else { continue }
                consumed += fresh.count
                var added: [Float] = []
                for buffer in fresh {
                    let rate = buffer.format.sampleRate
                    let mono = SpeechAudio.mono(of: buffer)
                    if rate == Double(SpeechAudio.sampleRate) {
                        added.append(contentsOf: mono)
                        continue
                    }
                    if resampler == nil || rate != resamplerRate {
                        resampler = try? MonoResampler(inputRate: rate)
                        resamplerRate = rate
                    }
                    if let out = try? resampler?.process(mono) { added.append(contentsOf: out) }
                }
                samples.append(contentsOf: added)
                segmenter.ingest(added)

                var changed = false
                while let action = segmenter.next() {
                    guard !Task.isCancelled else { return }
                    let range: Range<Int>
                    let locks: Bool
                    switch action {
                    case .transcribe(let r): range = r; locks = false
                    case .commit(let r): range = r; locks = true
                    }
                    let lo = min(range.lowerBound, samples.count)
                    let clip = Array(samples[lo..<max(lo, min(range.upperBound, samples.count))])
                    let text: String
                    do {
                        text = Self.display(try await engine.previewText(samples: clip, locale: locale))
                    } catch {
                        if !Task.isCancelled { Logger.log("Preview", "Preview transcription failed: \(error)") }
                        continue
                    }
                    guard !Task.isCancelled else { return }
                    if locks {
                        if !text.isEmpty { committed.append(text) }
                        provisional = ""
                    } else {
                        provisional = text
                    }
                    changed = true
                }
                if changed {
                    self?.onText?(PhraseSegmentation.joinPhraseTexts(committed), provisional)
                }
            }
        }
    }

    /// Stop, returning the stopped run so the caller can await a pass already inside the engine.
    /// Returned rather than kept here: a caller that waits later must wait on ITS run, never on (or
    /// cancel) the run of a dictation started in the meantime.
    @discardableResult
    func stop() -> Task<Void, Never>? {
        let run = loop
        run?.cancel()
        loop = nil
        return run
    }

    private static func display(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = RuntimeConfig.shared.fillerStrippingActive ? FillerStripper.strip(trimmed).text : trimmed
        return Vocabulary.shared.apply(to: stripped)
    }
}
