#if BENCH
import Foundation
import BetterVoiceCore

/// Replays an audio file through the live preview's logic (`LiveSegmenter` + Cohere preview passes)
/// as if it were being spoken, and prints each update with its audio time and pass latency.
///
///   BetterVoice2 --bench-live <audio-file> [--from 0] [--seconds 60]
enum LiveBench {
    @MainActor
    static func run() async {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--bench-live"), idx + 1 < args.count else {
            print("Usage: BetterVoice2 --bench-live <audio-file> [--from 0] [--seconds 60]")
            return
        }
        let url = URL(fileURLWithPath: args[idx + 1])
        let from = value(args, "--from").flatMap(Double.init) ?? 0
        let seconds = value(args, "--seconds").flatMap(Double.init) ?? 60
        guard let all = try? SpeechAudio.samples(fromFile: url) else { print("could not read \(url.path)"); return }
        let lo = min(all.count, Int(from * 16_000))
        let hi = min(all.count, lo + Int(seconds * 16_000))
        let audio = Array(all[lo..<hi])
        let engine = CohereTranscriber.shared
        do { try await engine.prepare() } catch { print("prepare failed: \(error)"); return }
        _ = try? await engine.previewText(samples: Array(audio.prefix(16_000)), locale: nil)   // warm-up

        var segmenter = LiveSegmenter()
        var committed: [String] = []
        var latencies: [Double] = []
        let tick = Int(0.12 * 16_000)
        var position = 0
        while position < audio.count {
            let next = min(audio.count, position + tick)
            segmenter.ingest(Array(audio[position..<next]))
            position = next
            while let action = segmenter.next() {
                let (range, locks): (Range<Int>, Bool) = {
                    switch action {
                    case .transcribe(let r): return (r, false)
                    case .commit(let r): return (r, true)
                    }
                }()
                let clip = Array(audio[min(range.lowerBound, audio.count)..<min(range.upperBound, audio.count)])
                let t0 = CFAbsoluteTimeGetCurrent()
                let text = (try? await engine.previewText(samples: clip, locale: nil)) ?? ""
                let ms = (CFAbsoluteTimeGetCurrent() - t0) * 1000
                latencies.append(ms)
                let at = Double(position) / 16_000
                let span = String(format: "%.1f-%.1f", Double(range.lowerBound) / 16_000, Double(range.upperBound) / 16_000)
                if locks {
                    committed.append(text)
                    print(String(format: "%6.2fs  LOCK  [%@] %4.0f ms  %@", at, span, ms, text))
                } else {
                    print(String(format: "%6.2fs  pass  [%@] %4.0f ms  %@", at, span, ms, text))
                }
            }
        }
        latencies.sort()
        if !latencies.isEmpty {
            print(String(format: "passes: %d   latency median %.0f ms   p95 %.0f ms   max %.0f ms",
                         latencies.count, latencies[latencies.count / 2],
                         latencies[min(latencies.count - 1, latencies.count * 95 / 100)], latencies.last!))
        }
        print("locked so far: \(committed.count) utterances")
    }

    private static func value(_ args: [String], _ key: String) -> String? {
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}
#endif
