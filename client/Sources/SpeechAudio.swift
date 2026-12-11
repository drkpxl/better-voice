@preconcurrency import AVFoundation
import Foundation

/// Audio in the one shape the speech model reads: 16 kHz, mono, `Float`.
///
/// Two entry points, both producing a single `[Float]` and no intermediate copy of the whole
/// recording beyond the one being built: a decoded file (chunked read, so an hour-long file never
/// exists as a second full-size buffer) and a `CapturedAudio` buffer from the microphone (native
/// rate, `Int16` or `Float32`, interleaved or not, any channel count).
enum SpeechAudio {
    static let sampleRate = 16_000

    // MARK: - Files

    /// Decode `url` (WAV, MP3, M4A, ... anything `AVAudioFile` reads) to 16 kHz mono.
    static func samples(fromFile url: URL) throws -> [Float] {
        let file: AVAudioFile
        do {
            file = try AVAudioFile(forReading: url)
        } catch {
            throw TranscriptionError.unreadableAudio("\(url.lastPathComponent): \(error)")
        }
        let format = file.processingFormat   // Float32, deinterleaved, native rate and channels
        let nativeRate = format.sampleRate
        guard nativeRate > 0, format.channelCount > 0 else {
            throw TranscriptionError.unreadableAudio("\(url.lastPathComponent): no audio format")
        }

        var result: [Float] = []
        result.reserveCapacity(Int(Double(file.length) / nativeRate * Double(sampleRate)) + 1024)
        let resampler = try MonoResampler(inputRate: nativeRate)

        let chunkFrames: AVAudioFrameCount = 1 << 18
        guard let chunk = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: chunkFrames) else {
            throw TranscriptionError.engineFailure("could not allocate a read buffer")
        }
        do {
            while file.framePosition < file.length {
                try file.read(into: chunk, frameCount: chunkFrames)
                if chunk.frameLength == 0 { break }
                result.append(contentsOf: try resampler.process(mono(of: chunk)))
            }
        } catch let error as TranscriptionError {
            throw error
        } catch {
            throw TranscriptionError.unreadableAudio("\(url.lastPathComponent): \(error)")
        }
        result.append(contentsOf: try resampler.finish())
        return result
    }

    // MARK: - Captured buffers

    /// Convert a microphone buffer to 16 kHz mono.
    static func samples(from buffer: AVAudioPCMBuffer) throws -> [Float] {
        let native = mono(of: buffer)
        guard !native.isEmpty else { return [] }
        let rate = buffer.format.sampleRate
        if rate == Double(sampleRate) { return native }
        let resampler = try MonoResampler(inputRate: rate)
        var out = try resampler.process(native)
        out.append(contentsOf: try resampler.finish())
        return out
    }

    /// Average all channels of `buffer` into one array at the buffer's own rate. Handles `Int16` and
    /// `Float32`, interleaved or not -- the same two sample formats `VoiceModule.rms` reads.
    static func mono(of buffer: AVAudioPCMBuffer) -> [Float] {
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        guard frames > 0, channels > 0 else { return [] }
        // For interleaved audio there is one pointer and samples sit `stride` apart; for
        // deinterleaved audio there is one pointer per channel and `stride` is 1.
        let stride = buffer.stride
        let interleaved = buffer.format.isInterleaved
        var out = [Float](repeating: 0, count: frames)

        if let data = buffer.floatChannelData {
            for ch in 0..<channels {
                let base = interleaved ? data[0] + ch : data[ch]
                for i in 0..<frames { out[i] += base[i * stride] }
            }
        } else if let data = buffer.int16ChannelData {
            let scale: Float = 1.0 / 32768.0
            for ch in 0..<channels {
                let base = interleaved ? data[0] + ch : data[ch]
                for i in 0..<frames { out[i] += Float(base[i * stride]) * scale }
            }
        } else {
            return []
        }
        if channels > 1 {
            let inverse = 1.0 / Float(channels)
            for i in 0..<frames { out[i] *= inverse }
        }
        return out
    }
}

/// Mono `Float` -> 16 kHz mono `Float`, fed in pieces. One `AVAudioConverter` is kept across pieces so
/// the filter state carries over chunk boundaries (a fresh converter per chunk would click at every
/// seam), and `finish()` flushes the tail.
final class MonoResampler {
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let ratio: Double

    init(inputRate: Double) throws {
        guard let input = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: inputRate, channels: 1, interleaved: false),
              let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Double(SpeechAudio.sampleRate), channels: 1, interleaved: false) else {
            throw TranscriptionError.engineFailure("unsupported sample rate \(inputRate)")
        }
        inputFormat = input
        outputFormat = output
        ratio = output.sampleRate / input.sampleRate
        if inputRate == Double(SpeechAudio.sampleRate) {
            converter = nil
        } else {
            guard let made = AVAudioConverter(from: input, to: output) else {
                throw TranscriptionError.engineFailure("no converter from \(inputRate) Hz")
            }
            converter = made
        }
    }

    func process(_ samples: [Float]) throws -> [Float] {
        guard let converter else { return samples }
        guard !samples.isEmpty else { return [] }
        guard let input = AVAudioPCMBuffer(pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)) else {
            throw TranscriptionError.engineFailure("could not allocate a resample buffer")
        }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { src in
            input.floatChannelData![0].update(from: src.baseAddress!, count: samples.count)
        }
        return try run(converter, supply: input)
    }

    func finish() throws -> [Float] {
        guard let converter else { return [] }
        return try run(converter, supply: nil)
    }

    /// Pull converted audio until the converter has nothing more for the input given. `supply` nil
    /// means end of stream.
    private func run(_ converter: AVAudioConverter, supply: AVAudioPCMBuffer?) throws -> [Float] {
        let inputFrames = Double(supply?.frameLength ?? 0)
        // Room for the converted samples plus the filter's flushed tail.
        let capacity = AVAudioFrameCount(inputFrames * ratio) + 4096
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
            throw TranscriptionError.engineFailure("could not allocate a resample output buffer")
        }
        var provided = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = supply == nil ? .endOfStream : .noDataNow
                return nil
            }
            provided = true
            if let supply {
                outStatus.pointee = .haveData
                return supply
            }
            outStatus.pointee = .endOfStream
            return nil
        }
        if status == .error {
            throw TranscriptionError.engineFailure("resample failed: \(error?.localizedDescription ?? "unknown")")
        }
        let count = Int(output.frameLength)
        guard count > 0, let data = output.floatChannelData else { return [] }
        return Array(UnsafeBufferPointer(start: data[0], count: count))
    }
}
