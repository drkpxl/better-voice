#if BENCH
@preconcurrency import AVFoundation
import Foundation
import MLX
import BetterVoiceCore

/// Headless engine-level checks (BENCH builds only), for comparing speech engines without a GUI.
///
/// Usage:
///   BetterVoice2 --bench-transcribe <audio-file> [--engine whisper-large-v3-turbo] [--locale en]
///                [--block-seconds 300] [--cancel-after 4] [--head 5] [--output result.json]
///       Transcribes the file through the engine's file path and prints engine, wall time, real-time
///       factor, phrase count, the first/last phrases with times, progress callbacks and (Whisper)
///       loop-guard events. `--block-seconds 100000` forces one block over the whole file, which
///       reproduces a whole-file decode (the condition under which turbo looped at ~2708 s).
///       `--cancel-after S` cancels the task S seconds in and reports how it ended.
///   BetterVoice2 --bench-diarize <audio-file> --output intervals.json
///       Dumps the offline diarizer's speaker intervals (engine-independent), to score engines' phrase
///       timings against one speaker timeline.
///   BetterVoice2 --bench-latency <audio-file> [--engine ...] [--from 600] [--runs 5]
///       In-memory path: a 3/10/30 s clip and the 12 s live-preview window, each handed over as a
///       48 kHz Int16 stereo `CapturedAudio` (what the microphone produces), timed over several runs;
///       then resident memory before load, after load, after use and after `unload()`.
enum EngineBench {

    // MARK: - File path

    @MainActor
    static func runTranscribe() async {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--bench-transcribe"), idx + 1 < args.count else {
            print("Usage: BetterVoice2 --bench-transcribe <audio-file> [--engine <raw>] [--locale en] [--block-seconds N] [--cancel-after S] [--head N] [--output file.json]")
            return
        }
        let url = URL(fileURLWithPath: args[idx + 1])
        let locale = value(args, "--locale").map { Locale(identifier: $0) }
        let head = value(args, "--head").flatMap(Int.init) ?? 5
        let cancelAfter = value(args, "--cancel-after").flatMap(Double.init)
        let engine = SpeechEngines.current
        let whisper = engine as? WhisperTranscriber
        if let seconds = value(args, "--block-seconds").flatMap(Double.init), let whisper {
            await whisper.setBlockTargetSeconds(seconds)
        }

        print("engine: \(engine.engineID)")
        print("file: \(url.path)")
        let before = Memory2.read()
        let t0 = CFAbsoluteTimeGetCurrent()
        do { try await engine.prepare() } catch {
            print("prepare failed: \(error)")
            return
        }
        let loadSeconds = CFAbsoluteTimeGetCurrent() - t0
        let afterLoad = Memory2.read()
        print(String(format: "load: %.2f s  resident %.0f -> %.0f MB (footprint %.0f -> %.0f MB)",
                     loadSeconds, before.resident, afterLoad.resident, before.footprint, afterLoad.footprint))

        let ticks = Ticks()
        let started = CFAbsoluteTimeGetCurrent()
        let task = Task { () throws -> Transcript in
            try await engine.transcribe(fileURL: url, locale: locale, progress: { ticks.add($0) })
        }
        var cancelRequestedAt: Double?
        if let cancelAfter {
            Task {
                try? await Task.sleep(for: .seconds(cancelAfter))
                cancelRequestedAt = CFAbsoluteTimeGetCurrent()
                task.cancel()
            }
        }

        let transcript: Transcript
        do {
            transcript = try await task.value
        } catch is CancellationError {
            let returned = CFAbsoluteTimeGetCurrent()
            print(String(format: "CANCELLED: task returned CancellationError %.2f s after cancel() (%.2f s after start); progress callbacks before cancel: %d, last %.3f",
                         returned - (cancelRequestedAt ?? returned), returned - started, ticks.values.count, ticks.values.last ?? 0))
            if let whisper, let report = await whisper.lastReport as WhisperRunReport? {
                print("report: blocks done \(report.blocksDone)/\(report.blocks), cancelled=\(report.cancelled)")
            }
            return
        } catch {
            print("FAILED: \(error)")
            return
        }
        let wall = CFAbsoluteTimeGetCurrent() - started
        let peak = Memory2.peakResident()
        let audio = transcript.audioDuration

        print(String(format: "wall: %.2f s   audio: %.1f s   real-time factor: %.4f (%.1fx real time)", wall, audio, wall / max(audio, 0.001), audio / max(wall, 0.001)))
        print(String(format: "peak resident (process): %.0f MB   MLX peak GPU: %.2f GB   resident now: %.0f MB", peak, Double(Memory.peakMemory) / 1e9, Memory2.read().resident))
        print("phrases: \(transcript.phrases.count)   chars: \(transcript.text.count)   words: \(transcript.words.count)")
        let valueList = ticks.values
        print("progress callbacks: \(valueList.count)" + (valueList.isEmpty ? "" : String(format: "  first %.3f  last %.3f  monotonic: %@", valueList.first!, valueList.last!, zip(valueList, valueList.dropFirst()).allSatisfy { $0 <= $1 } ? "yes" : "NO")))
        if let whisper {
            let r = await whisper.lastReport
            print("blocks: \(r.blocksDone)/\(r.blocks)   segments: \(r.segments)   language: \(r.language)")
            print(String(format: "decode: %.2f s   generate per block (s): %@", r.decodeSeconds, r.blockSeconds.map { String(format: "%.1f", $0) }.joined(separator: " ")))
            if r.loopEvents.isEmpty { print("loop guard: no loops detected") }
            for e in r.loopEvents {
                switch e.outcome {
                case .repaired(let pad, let text):
                    print(String(format: "loop guard: %.1f-%.1f s [%@] REPAIRED (re-run with %.0f s padding) -> \"%@\"", e.start, e.end, e.reason, pad, text))
                case .keptOriginal:
                    print(String(format: "loop guard: %.1f-%.1f s [%@] KEPT ORIGINAL (re-run still looped)", e.start, e.end, e.reason))
                }
            }
            if let d = r.droppedSilentTail {
                print(String(format: "dropped silent tail: %.1f-%.1f s \"%@\"", d.start, d.end, d.text))
            }
        }
        print("--- first \(head) phrases")
        for p in transcript.phrases.prefix(head) { print(String(format: "[%8.2f - %8.2f] %@", p.start, p.end, p.text)) }
        print("--- last \(head) phrases")
        for p in transcript.phrases.suffix(head) { print(String(format: "[%8.2f - %8.2f] %@", p.start, p.end, p.text)) }

        if let out = value(args, "--output") {
            let json: [String: Any] = [
                "engine": engine.engineID, "file": url.path, "wall_s": wall, "audio_s": audio,
                "rtf": wall / max(audio, 0.001), "text": transcript.text,
                "phrases": transcript.phrases.map { ["start": $0.start, "end": $0.end, "text": $0.text] as [String: Any] },
                "words": transcript.words.map { ["start": $0.start, "end": $0.end, "text": $0.text] as [String: Any] },
            ]
            if let data = try? JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: out))
                print("wrote \(out)")
            }
        }
    }

    // MARK: - Diarization intervals

    /// Dump the offline diarizer's speaker intervals for a file (engine-independent), so engines'
    /// phrase timings can be scored against the same speaker timeline.
    @MainActor
    static func runDiarize() async {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--bench-diarize"), idx + 1 < args.count,
              let out = value(args, "--output") else {
            print("Usage: BetterVoice2 --bench-diarize <audio-file> --output intervals.json")
            return
        }
        do {
            let segments = try await OfflineDiarizerHost.shared.process(URL(fileURLWithPath: args[idx + 1])) { _, _ in }
            let json = segments.map { ["speaker": $0.speakerId, "start": Double($0.startTimeSeconds), "end": Double($0.endTimeSeconds)] as [String: Any] }
            let data = try JSONSerialization.data(withJSONObject: json, options: [.prettyPrinted, .sortedKeys])
            try data.write(to: URL(fileURLWithPath: out))
            print("wrote \(segments.count) intervals to \(out)")
        } catch {
            print("diarization failed: \(error)")
        }
    }

    // MARK: - In-memory path

    @MainActor
    static func runLatency() async {
        let args = CommandLine.arguments
        guard let idx = args.firstIndex(of: "--bench-latency"), idx + 1 < args.count else {
            print("Usage: BetterVoice2 --bench-latency <audio-file> [--engine <raw>] [--from 600] [--runs 5]")
            return
        }
        let url = URL(fileURLWithPath: args[idx + 1])
        let from = value(args, "--from").flatMap(Double.init) ?? 600
        let runs = value(args, "--runs").flatMap(Int.init) ?? 5
        let engine = SpeechEngines.current
        print("engine: \(engine.engineID)   supportsLivePreview: \(engine.supportsLivePreview)")

        guard let all = try? WhisperAudio.samples(fromFile: url) else { print("could not read \(url.path)"); return }
        let start = Int(from * 16_000)
        guard all.count > start + 30 * 16_000 else { print("file too short for --from \(from)"); return }

        let m0 = Memory2.read()
        let t0 = CFAbsoluteTimeGetCurrent()
        do { try await engine.prepare() } catch { print("prepare failed: \(error)"); return }
        let m1 = Memory2.read()
        print(String(format: "load: %.2f s", CFAbsoluteTimeGetCurrent() - t0))

        var first = true
        for (label, seconds) in [("3 s", 3.0), ("10 s", 10.0), ("12 s (preview window)", 12.0), ("30 s", 30.0)] {
            let clip = Array(all[start..<(start + Int(seconds * 16_000))])
            guard let buffer = microphoneBuffer(from16k: clip) else { print("buffer failed"); return }
            let audio = CapturedAudio(buffer)
            do {
                // One untimed warm-up (kernel compilation on the first call after load).
                let w0 = CFAbsoluteTimeGetCurrent()
                let warm = try await engine.transcribe(audio: audio, locale: nil)
                if first { print(String(format: "first call after load (warm-up): %.0f ms", (CFAbsoluteTimeGetCurrent() - w0) * 1000)); first = false }
                var times: [Double] = []
                for _ in 0..<runs {
                    let t = CFAbsoluteTimeGetCurrent()
                    _ = try await engine.transcribe(audio: audio, locale: nil)
                    times.append((CFAbsoluteTimeGetCurrent() - t) * 1000)
                }
                times.sort()
                print(String(format: "%-22@ median %6.0f ms  min %6.0f  max %6.0f  (%d runs)  %@", label as NSString, times[times.count / 2], times.first!, times.last!, runs, String(warm.text.prefix(70))))
            } catch {
                print("\(label) failed: \(error)")
            }
        }
        let m2 = Memory2.read()
        print(String(format: "memory (MB resident / footprint): start %.0f / %.0f   after load %.0f / %.0f   after use %.0f / %.0f   MLX active %.0f cache %.0f",
                     m0.resident, m0.footprint, m1.resident, m1.footprint, m2.resident, m2.footprint,
                     Double(Memory.activeMemory) / 1e6, Double(Memory.cacheMemory) / 1e6))
        await engine.unload()
        try? await Task.sleep(for: .seconds(1))
        let m3 = Memory2.read()
        print(String(format: "after unload():  %.0f / %.0f   MLX active %.0f cache %.0f   (isReady=%@)",
                     m3.resident, m3.footprint, Double(Memory.activeMemory) / 1e6, Double(Memory.cacheMemory) / 1e6,
                     await engine.isReady ? "true" : "false"))
    }

    /// 16 kHz mono floats as the microphone path would hand them over: 48 kHz, Int16, interleaved stereo.
    private static func microphoneBuffer(from16k samples: [Float]) -> AVAudioPCMBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true) else { return nil }
        let frames = samples.count * 3
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)),
              let data = buffer.int16ChannelData else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            // Linear interpolation 16 k -> 48 k.
            let pos = Double(i) / 3.0
            let a = Int(pos)
            let b = min(a + 1, samples.count - 1)
            let f = Float(pos - Double(a))
            let v = samples[a] * (1 - f) + samples[b] * f
            let s = Int16(max(-1, min(1, v)) * 32767)
            data[0][i * 2] = s
            data[0][i * 2 + 1] = s
        }
        return buffer
    }

    private static func value(_ args: [String], _ key: String) -> String? {
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        return args[i + 1]
    }
}

/// Progress values received, in order. A class because the callback is `@Sendable`.
private final class Ticks: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Double] = []
    func add(_ v: Double) { lock.lock(); storage.append(v); lock.unlock() }
    var values: [Double] { lock.lock(); defer { lock.unlock() }; return storage }
}

/// Process memory readings (MB): resident set and physical footprint (what Activity Monitor shows).
enum Memory2 {
    static func read() -> (resident: Double, footprint: Double) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        guard kr == KERN_SUCCESS else { return (0, 0) }
        return (Double(info.resident_size) / 1_048_576, Double(info.phys_footprint) / 1_048_576)
    }

    /// Highest resident size over the process lifetime, from `getrusage`.
    static func peakResident() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_maxrss) / 1_048_576   // bytes on macOS
    }
}
#endif
