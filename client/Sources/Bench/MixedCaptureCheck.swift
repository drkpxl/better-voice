#if BENCH
@preconcurrency import AVFoundation
import Foundation

/// Reproduces the Webcam AC410 quirk: the first buffer Int16 interleaved stereo, the rest Float32
/// deinterleaved stereo. Concatenates them as the dictation recorder does and transcribes the result.
///
///   BetterVoice2 --bench-mixed-capture <audio-file>
enum MixedCaptureCheck {
    @MainActor
    static func run() async -> Bool {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--bench-mixed-capture"), i + 1 < args.count,
              let samples = try? SpeechAudio.samples(fromFile: URL(fileURLWithPath: args[i + 1])) else {
            print("Usage: BetterVoice2 --bench-mixed-capture <audio-file>"); return false
        }
        // Upsample to 48 kHz stereo by repetition: crude, but it is the format path under test.
        let rate = 48_000.0
        let stereo48 = samples.flatMap { [$0, $0, $0] }
        let int16Format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: rate, channels: 2, interleaved: true)!
        let floatFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 2, interleaved: false)!
        var buffers: [AVAudioPCMBuffer] = []
        var pos = 0
        while pos < stereo48.count {
            let n = min(512, stereo48.count - pos)
            if buffers.isEmpty {
                let b = AVAudioPCMBuffer(pcmFormat: int16Format, frameCapacity: AVAudioFrameCount(n))!
                b.frameLength = AVAudioFrameCount(n)
                for f in 0..<n {
                    let v = Int16(max(-1, min(1, stereo48[pos + f])) * 32767)
                    b.int16ChannelData![0][f * 2] = v
                    b.int16ChannelData![0][f * 2 + 1] = v
                }
                buffers.append(b)
            } else {
                let b = AVAudioPCMBuffer(pcmFormat: floatFormat, frameCapacity: AVAudioFrameCount(n))!
                b.frameLength = AVAudioFrameCount(n)
                for ch in 0..<2 { for f in 0..<n { b.floatChannelData![ch][f] = stereo48[pos + f] } }
                buffers.append(b)
            }
            pos += n
        }
        guard let joined = DictationRecorder.concatenate(buffers) else {
            print("FAIL: concatenate returned nil (audio discarded)"); return false
        }
        let seconds = Double(joined.frameLength) / joined.format.sampleRate
        print(String(format: "joined: %.2f s at %.0f Hz, %d ch (source %.2f s)", seconds, joined.format.sampleRate,
                     joined.format.channelCount, Double(samples.count) / 16_000))
        do {
            let t = try await SpeechEngines.current.transcribe(audio: CapturedAudio(joined), locale: nil)
            print("text: \(t.text.prefix(160))")
            return !t.text.isEmpty && abs(seconds - Double(samples.count) / 16_000) < 0.1
        } catch {
            print("FAIL: \(error)"); return false
        }
    }
}
#endif
