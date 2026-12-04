#if BENCH
@preconcurrency import AVFoundation
import Foundation

/// Round-trip check for `PCMWavWriter`: `BetterVoice2 --bench-wavwriter`.
///
/// Feeds the writer the buffer sequence a USB stereo mic produces when a meeting recording starts —
/// one interleaved Int16 buffer, then deinterleaved Float32 — plus an interleaved Float32 run like
/// the system-audio tap's, and reads the file back with `AVAudioFile`. Each channel carries a
/// different sine, so a dropped buffer, a channel swap or a half-length (double-speed) file all
/// show up as a wrong frame count or a wrong sample. Exits non-zero on any mismatch.
enum WavWriterCheck {
    private static let sampleRate = 48_000.0
    private static let frames = 512

    static func run() -> Bool {
        let sequences: [(String, [Layout])] = [
            ("usb-mic: int16 interleaved, then float deinterleaved", [.int16Interleaved] + Array(repeating: .floatDeinterleaved, count: 9)),
            ("system tap: float interleaved", Array(repeating: .floatInterleaved, count: 10)),
            ("float deinterleaved only", Array(repeating: .floatDeinterleaved, count: 10)),
        ]
        var allOK = true
        for (name, layouts) in sequences {
            let ok = check(name: name, layouts: layouts)
            allOK = allOK && ok
        }
        print(allOK ? "WAV WRITER CHECK PASSED" : "WAV WRITER CHECK FAILED")
        return allOK
    }

    private enum Layout { case int16Interleaved, floatInterleaved, floatDeinterleaved }

    /// Left = 440 Hz, right = 1000 Hz at half amplitude, continuous across buffers.
    private static func sample(channel: Int, frame: Int) -> Float {
        let hz = channel == 0 ? 440.0 : 1000.0
        let amp = channel == 0 ? 0.5 : 0.25
        return Float(amp * sin(2 * Double.pi * hz * Double(frame) / sampleRate))
    }

    private static func makeBuffer(_ layout: Layout, startFrame: Int) -> AVAudioPCMBuffer? {
        let common: AVAudioCommonFormat = layout == .int16Interleaved ? .pcmFormatInt16 : .pcmFormatFloat32
        let interleaved = layout != .floatDeinterleaved
        guard let format = AVAudioFormat(commonFormat: common, sampleRate: sampleRate, channels: 2, interleaved: interleaved),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)) else { return nil }
        buffer.frameLength = AVAudioFrameCount(frames)
        let stride = buffer.stride
        for channel in 0..<2 {
            for frame in 0..<frames {
                let value = sample(channel: channel, frame: startFrame + frame)
                if let data = buffer.int16ChannelData {
                    data[channel][frame * stride] = Int16((value * 32767).rounded())
                } else if let data = buffer.floatChannelData {
                    data[channel][frame * stride] = value
                }
            }
        }
        return buffer
    }

    private static func check(name: String, layouts: [Layout]) -> Bool {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("wavwriter-check-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }

        let writer = PCMWavWriter(url: url, logLabel: "WavWriterCheck")
        for (index, layout) in layouts.enumerated() {
            guard let buffer = makeBuffer(layout, startFrame: index * frames) else {
                print("FAIL [\(name)]: could not build a test buffer")
                return false
            }
            writer.write(buffer: buffer)
        }
        writer.finalize()

        let expectedFrames = layouts.count * frames
        do {
            let file = try AVAudioFile(forReading: url)
            let format = file.processingFormat
            guard let read = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(file.length)) else {
                print("FAIL [\(name)]: could not allocate the read buffer")
                return false
            }
            try file.read(into: read)
            guard Int(file.length) == expectedFrames, format.sampleRate == sampleRate, format.channelCount == 2,
                  let data = read.floatChannelData else {
                print("FAIL [\(name)]: read \(file.length) frames at \(format.sampleRate) Hz, \(format.channelCount) ch; expected \(expectedFrames) at \(sampleRate) Hz, 2 ch")
                return false
            }
            var worst: Float = 0
            for channel in 0..<2 {
                for frame in 0..<expectedFrames {
                    worst = max(worst, abs(data[channel][frame] - sample(channel: channel, frame: frame)))
                }
            }
            // Int16 quantization is 1/32768; anything near a sample's amplitude means wrong data.
            let ok = worst < 0.001
            print("\(ok ? "ok  " : "FAIL") [\(name)]: \(file.length) frames, 2 ch, max sample error \(worst)")
            return ok
        } catch {
            print("FAIL [\(name)]: \(error)")
            return false
        }
    }
}
#endif
