#if BENCH
import AVFoundation
import FluidAudio
import BetterVoiceCore

/// Headless check of the meeting silence detector (BENCH builds only). Feeds real audio files
/// through the SAME code the capturers use — `VoiceFeed.push(AVAudioPCMBuffer)` →
/// `VoiceActivityAnalyzer.analyze` (Silero via FluidAudio) → `MeetingSilenceMonitor` — on a
/// synthetic clock, so a 3-minute meeting takes seconds, and prints what the detector saw.
///
/// Inputs used for the numbers in the commit message (all Wikimedia Commons, public domain or CC0;
/// convert to WAV with ffmpeg, e.g. `-c:a pcm_f32le`, keeping the native sample rate):
///   speech: "Barack Obama inauguration speech 2009.ogg" (from 5:00), "State of the Union Address
///           (January 25, 2011) Barack Obama (WhiteHouse.gov).ogg" (from 2:00) — US government works;
///   typing: "Computer keyboard.ogg", "Laptop keyboard.ogg"; fan: "Table ventilator.ogg";
///   music:  "Chopin - Waltz in A minor, B 150.ogg", "Minuet in G (Beethoven), piano.ogg".
///
/// Usage:
///   BetterVoice2 --bench-silence [--sys FILE[@LEAD[+DUR]]] [--mic FILE[@LEAD[+DUR]]]
///                [--total SECONDS] [--fmt f32i|i16|f32p] [--ane] [--model-dir DIR]
///                [--timeline] [--ref]
///
/// - `FILE@LEAD+DUR`: the track is digital silence for LEAD seconds, then plays FILE (looped if
///   DUR is longer than it) for DUR seconds, then digital silence again. A track that is not given
///   is ABSENT (never pushes anything), like a mic that failed to start.
/// - `--fmt`: the sample layout handed to `push`: interleaved Float32 (what the Core Audio tap
///   delivers), interleaved Int16 (a Bluetooth mic), or planar Float32.
/// - `--ref`: also compares the detector's per-frame probabilities, via the cheap in-app resampler,
///   against FluidAudio's own `AudioConverter` resample of the same file (first track only).
/// - `--ane`: let CoreML use the Neural Engine too (the app uses CPU only).
/// - `--model-dir`: where to cache the VAD model, instead of the app's real support directory.
enum SilenceBenchmark {

    private struct TrackSpec {
        let url: URL
        let lead: Double
        let duration: Double?
    }

    private enum SampleFormat: String { case f32i, i16, f32p }

    private final class Track {
        let spec: TrackSpec
        let rate: Double
        let channels: Int
        let samples: [[Float]]          // per channel
        let format: AVAudioFormat
        var position = 0                // frames of simulated time elapsed on this track
        init?(spec: TrackSpec, fmt: SampleFormat) {
            guard let file = try? AVAudioFile(forReading: spec.url),
                  let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: buf)) != nil, let data = buf.floatChannelData else { return nil }
            self.spec = spec
            rate = file.processingFormat.sampleRate
            channels = Int(file.processingFormat.channelCount)
            samples = (0..<channels).map { Array(UnsafeBufferPointer(start: data[$0], count: Int(buf.frameLength))) }
            let common: AVAudioCommonFormat = fmt == .i16 ? .pcmFormatInt16 : .pcmFormatFloat32
            format = AVAudioFormat(commonFormat: common, sampleRate: rate, channels: AVAudioChannelCount(channels), interleaved: fmt != .f32p)!
        }

        /// The next `frames` frames of the simulated track, in the requested layout.
        func nextBuffer(frames: Int, fmt: SampleFormat) -> AVAudioPCMBuffer {
            let buf = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
            buf.frameLength = AVAudioFrameCount(frames)
            let leadFrames = Int(spec.lead * rate)
            let endFrame = spec.duration.map { leadFrames + Int($0 * rate) } ?? Int.max
            let n = samples[0].count
            let stride = buf.stride
            for i in 0..<frames {
                let pos = position + i
                let playing = pos >= leadFrames && pos < endFrame && n > 0
                for c in 0..<channels {
                    let v: Float = playing ? samples[c][(pos - leadFrames) % n] : 0
                    switch fmt {
                    case .f32i: buf.floatChannelData![0][i * stride + c] = v
                    case .f32p: buf.floatChannelData![c][i] = v
                    case .i16: buf.int16ChannelData![0][i * stride + c] = Int16(max(-1, min(1, v)) * 32767)
                    }
                }
            }
            position += frames
            return buf
        }
    }

    @MainActor
    static func run() async {
        let args = CommandLine.arguments
        func value(_ key: String) -> String? {
            guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
            return args[i + 1]
        }
        func spec(_ raw: String?) -> TrackSpec? {
            guard let raw else { return nil }
            var rest = raw
            var duration: Double?
            var lead = 0.0
            if let plus = rest.lastIndex(of: "+"), let d = Double(rest[rest.index(after: plus)...]) {
                duration = d; rest = String(rest[..<plus])
            }
            if let at = rest.lastIndex(of: "@"), let l = Double(rest[rest.index(after: at)...]) {
                lead = l; rest = String(rest[..<at])
            }
            return TrackSpec(url: URL(fileURLWithPath: rest), lead: lead, duration: duration)
        }
        let fmt = SampleFormat(rawValue: value("--fmt") ?? "f32i") ?? .f32i
        let sysSpec = spec(value("--sys")), micSpec = spec(value("--mic"))
        guard sysSpec != nil || micSpec != nil else {
            print("Usage: BetterVoice2 --bench-silence [--sys FILE[@LEAD[+DUR]]] [--mic FILE[@LEAD[+DUR]]] [--total S] [--fmt f32i|i16|f32p] [--ane] [--ref] [--timeline]")
            return
        }
        guard let sysTrack = sysSpec.map({ Track(spec: $0, fmt: fmt) }) ?? .some(nil),
              let micTrack = micSpec.map({ Track(spec: $0, fmt: fmt) }) ?? .some(nil) else {
            print("Error: could not read an input file")
            return
        }
        let total = value("--total").flatMap(Double.init) ?? 150

        print("== model")
        let modelDir = value("--model-dir").map { URL(fileURLWithPath: $0, isDirectory: true) }
        let loadStart = Date()
        let units: VoiceActivityModel.MLComputeUnitsChoice = args.contains("--ane") ? .cpuAndNeuralEngine : .cpuOnly
        guard let manager = await VoiceActivityModel.shared.loadAndWait(baseDirectory: modelDir, computeUnits: units) else {
            print("Error: VAD model failed to load")
            return
        }
        print(String(format: "model ready in %.2fs (%@)", Date().timeIntervalSince(loadStart), units == .cpuOnly ? "cpuOnly" : "cpuAndNeuralEngine"))

        let analyzer = VoiceActivityAnalyzer()
        analyzer.setDetector(manager)
        var monitor = MeetingSilenceMonitor()

        var pushNanos: UInt64 = 0, analyzeCPU = 0.0, analyzeWall = 0.0
        var pushCalls = 0
        var observationsByTrack: [MeetingSilenceMonitor.Track: [VoiceActivityAnalyzer.Observation]] = [:]
        var firstConfirmed: Double?
        var events: [(Double, MeetingSilenceMonitor.Event)] = []

        let slice = 0.02          // simulated capture callback spacing
        let tick = 0.25           // watcher's analysis cadence
        var nextTick = tick
        var now = 0.0
        func describe(_ spec: TrackSpec?) -> String {
            guard let spec else { return "absent" }
            let dur = spec.duration.map { String($0) } ?? "inf"
            return "\(spec.url.lastPathComponent)@\(spec.lead)+\(dur)"
        }
        print("== run: total \(total)s, format \(fmt.rawValue), sys=\(describe(sysSpec)), mic=\(describe(micSpec))")

        while now < total {
            now += slice
            for (track, feed) in [(sysTrack, analyzer.systemFeed), (micTrack, analyzer.micFeed)] {
                guard let track else { continue }
                let frames = Int((track.rate * slice).rounded())
                let buffer = track.nextBuffer(frames: frames, fmt: fmt)   // not timed: stands in for the capturer's own buffer
                let t0 = DispatchTime.now().uptimeNanoseconds
                feed.push(buffer)
                pushNanos += DispatchTime.now().uptimeNanoseconds - t0
                pushCalls += 1
            }
            if now >= nextTick {
                nextTick += tick
                let c0 = cpuSeconds(), w0 = DispatchTime.now().uptimeNanoseconds
                let obs = await analyzer.analyze(now: now)
                analyzeCPU += cpuSeconds() - c0
                analyzeWall += Double(DispatchTime.now().uptimeNanoseconds - w0) / 1e9
                for o in obs {
                    observationsByTrack[o.track, default: []].append(o)
                    let wasHeard = monitor.hasHeardVoice
                    if let e = monitor.observe(track: o.track, at: o.time, voice: o.voice) { events.append((o.time, e)) }
                    if !wasHeard && monitor.hasHeardVoice { firstConfirmed = o.time }
                }
                if let e = monitor.advance(to: now) { events.append((now, e)) }
            }
        }

        print("== per-track verdicts (frame = 256 ms, voice = p >= \(VoiceActivityAnalyzer.voiceProbabilityThreshold))")
        for (name, trackKey, track) in [("system", MeetingSilenceMonitor.Track.system, sysTrack), ("mic", .mic, micTrack)] {
            guard let track else { print("\(name): absent"); continue }
            let obs = observationsByTrack[trackKey] ?? []
            let voice = obs.filter(\.voice)
            print(String(format: "%@: %d frames, %d voice (%.1f%%), mean p %.3f, max p %.3f, track rate %.0f Hz x %d ch",
                         name, obs.count, voice.count, 100 * Double(voice.count) / Double(max(obs.count, 1)),
                         obs.map { Double($0.probability) }.reduce(0, +) / Double(max(obs.count, 1)),
                         Double(obs.map(\.probability).max() ?? 0), track.rate, track.channels))
            if let first = voice.first {
                print(String(format: "  first voice frame at t=%.2fs (track audio starts at %.2fs → +%.2fs)", first.time, track.spec.lead, first.time - track.spec.lead))
            } else {
                print("  no voice frames")
            }
            if args.contains("--timeline") {
                var line = "  timeline (10 s buckets, % voice frames): "
                var bucket = 0
                while Double(bucket) * 10 < total {
                    let inBucket = obs.filter { $0.time > Double(bucket) * 10 && $0.time <= Double(bucket + 1) * 10 }
                    let pct = inBucket.isEmpty ? 0 : 100 * inBucket.filter(\.voice).count / inBucket.count
                    line += "\(pct) "
                    bucket += 1
                }
                print(line)
            }
        }
        if let firstConfirmed { print(String(format: "monitor: first confirmed voice at t=%.2fs", firstConfirmed)) } else { print("monitor: voice never confirmed") }
        if events.isEmpty { print("monitor events: none") }
        for (time, event) in events {
            switch event {
            case .promptNow(let limit): print(String(format: "monitor event: PROMPT at t=%.2fs (silentFor %.0fs)", time, limit))
            case .dismissPrompt: print(String(format: "monitor event: DISMISS at t=%.2fs", time))
            }
        }

        print("== cost")
        let audioSeconds = total
        let tracks = [sysTrack, micTrack].compactMap { $0 }.count
        print(String(format: "push (resample+ring) : %.1f µs per 20 ms push call; %.3f ms of thread time per second of recording (%d track(s))",
                     Double(pushNanos) / 1e3 / Double(max(pushCalls, 1)), Double(pushNanos) / 1e6 / audioSeconds, tracks))
        print(String(format: "analyze (Silero)    : %d chunks, model wall %.3f ms per chunk, %.2f ms wall per second of audio, process CPU %.2f ms per second of audio (%.2f%% of one core)",
                     analyzer.chunksProcessed, analyzer.inferenceSeconds * 1000 / Double(max(analyzer.chunksProcessed, 1)),
                     analyzeWall * 1000 / audioSeconds, analyzeCPU * 1000 / audioSeconds, analyzeCPU / audioSeconds * 100))
        let sysDiag = analyzer.systemFeed.diagnostics, micDiag = analyzer.micFeed.diagnostics
        print("feeds: system skipped=\(sysDiag.skippedSlices) dropped=\(sysDiag.droppedSamples); mic skipped=\(micDiag.skippedSlices) dropped=\(micDiag.droppedSamples)")

        if args.contains("--ref"), let spec = sysSpec ?? micSpec {
            await compareWithReference(manager: manager, spec: spec, observations: observationsByTrack[sysSpec != nil ? .system : .mic] ?? [], seconds: min(total, 60))
        }
    }

    /// The in-app downsampler against FluidAudio's `AudioConverter`: do the per-frame probabilities
    /// (and the voice decision) agree?
    private static func compareWithReference(manager: VadManager, spec: TrackSpec, observations: [VoiceActivityAnalyzer.Observation], seconds: Double) async {
        print("== reference resample (AudioConverter) vs in-app resampler")
        do {
            let all = try AudioConverter().resampleAudioFile(spec.url)
            let usable = Int(min(seconds - spec.lead, Double(all.count) / 16000) * 16000)
            let ref = try await manager.process(Array(all.prefix(usable)))
            let leadFrames = Int(spec.lead / VadChunk.seconds)
            let mine = observations.dropFirst(leadFrames).map(\.probability)
            let n = min(ref.count, mine.count) - 1
            guard n > 0 else { print("not enough frames to compare"); return }
            var absDiff = 0.0, agree = 0
            for i in 0..<n {
                absDiff += Double(abs(ref[i].probability - mine[i]))
                if (ref[i].probability >= VoiceActivityAnalyzer.voiceProbabilityThreshold) == (mine[i] >= VoiceActivityAnalyzer.voiceProbabilityThreshold) { agree += 1 }
            }
            print(String(format: "%d frames compared: mean |Δp| = %.3f, same voice/no-voice verdict on %.1f%%", n, absDiff / Double(n), 100 * Double(agree) / Double(n)))
        } catch {
            print("reference comparison failed: \(error)")
        }
    }

    private static func cpuSeconds() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        func s(_ t: timeval) -> Double { Double(t.tv_sec) + Double(t.tv_usec) / 1e6 }
        return s(usage.ru_utime) + s(usage.ru_stime)
    }
}
#endif
