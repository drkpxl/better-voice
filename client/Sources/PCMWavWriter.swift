@preconcurrency import AVFoundation
import BetterVoiceCore

/// Streams PCM frames to a `.wav` file, patching the 44-byte header on `finalize()`.
///
/// Single implementation shared by `SystemAudioCapturer` and `MicCapturer` — the two-file
/// meeting capture's system and mic WAVs respectively — which previously carried byte-for-byte
/// copies of this logic. Opens lazily on the first
/// `write(_:)` (capturing the sample rate and channel count), streams frames buffered in memory
/// and flushed roughly once per second (instead of a syscall per callback), then seeks to 0 and
/// writes the real header via `makeWavHeader` once the total data size is known.
///
/// **The file is always interleaved Float32**, whatever encoding the buffers arrive in. The writer
/// used to copy the first `AudioBuffer`'s bytes under a header describing the first buffer's format,
/// which was wrong twice over for any mic that is not mono Float32:
///
/// - A capture session can change sample *encoding* without changing the audio. A USB webcam mic
///   delivers its first buffer as interleaved Int16 and every later one as deinterleaved Float32
///   when the system-audio tap has just been created alongside it. Treating that as a format change
///   dropped the entire recording after the first 512 frames.
/// - A deinterleaved buffer keeps each channel in its own `AudioBuffer`. Copying only the first one
///   under a two-channel header wrote half the samples, so the file played at double speed.
///
/// Converting every buffer to one canonical layout removes both: encoding and interleaving are no
/// longer part of what the header promises. Only a change in sample rate or channel count is a real
/// format change now.
///
/// Not thread-safe: callers invoke `write`/`finalize` serially from a single capture queue,
/// matching the previous per-class behavior.
final class PCMWavWriter {
    private let url: URL
    private let logLabel: String

    private var fileHandle: FileHandle?
    /// Fixed by the first buffer; what the header will say.
    private var sampleRate: Double = 0
    private var channelCount: Int = 0
    private var dataSize: UInt32 = 0
    private var pending = Data()
    /// Reused across writes so converting a buffer does not allocate once it has grown to size.
    private var scratch: [Float] = []

    /// Set once a buffer arrived at a different rate or channel count than the header describes.
    private var loggedFormatChange = false
    /// How many buffers were dropped for that reason. Reported by `finalize()` so a short recording
    /// has a stated cause in the log rather than looking like the capture simply ended early.
    private var droppedFormatChangeBuffers = 0
    /// Set once a buffer arrived in a sample encoding this writer cannot read.
    private var loggedUnsupportedEncoding = false
    private var flushThreshold = 0   // bytes ≈ 1s of audio; set when the format is known

    init(url: URL, logLabel: String) {
        self.url = url
        self.logLabel = logLabel
    }

    /// Append a buffer's audio as interleaved Float32. Opens the file on first call.
    func write(buffer: AVAudioPCMBuffer) {
        let format = buffer.format
        let channels = Int(format.channelCount)
        let frames = Int(buffer.frameLength)
        guard channels > 0, format.sampleRate > 0 else { return }

        if fileHandle == nil {
            sampleRate = format.sampleRate
            channelCount = channels
            flushThreshold = Int(sampleRate) * channels * MemoryLayout<Float>.size  // ~1s
            let dir = url.deletingLastPathComponent()
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: url.path, contents: nil)
            fileHandle = try? FileHandle(forWritingTo: url)
            fileHandle?.write(Data(count: 44))  // header placeholder, patched in finalize()
            dataSize = 0
        }

        // The header is patched in once, at `finalize()`, from the FIRST buffer's rate and channel
        // count. Appending audio at a different rate under that header does not fail — it produces
        // a file that plays at the wrong speed and pitch from the switch onwards, which is the
        // failure mode `makeWavHeader` warns about and the same one `DictationRecorder.concatenate`
        // refuses to create. A Bluetooth route change is the realistic trigger: opening mic capture
        // switches AirPods into hands-free SCO, which can move the sample rate mid-recording.
        //
        // Dropped rather than resampled: a truthful short file beats a corrupt long one, and
        // resampling on the capture callback is not something to add untested. Logged once, not per
        // buffer, so a sustained mismatch cannot flood the log.
        guard format.sampleRate == sampleRate, channels == channelCount else {
            if !loggedFormatChange {
                loggedFormatChange = true
                Logger.log(logLabel, "Capture format changed mid-recording "
                    + "(\(sampleRate)Hz/\(channelCount)ch -> "
                    + "\(format.sampleRate)Hz/\(channels)ch); "
                    + "dropping subsequent buffers to keep the WAV header truthful")
            }
            droppedFormatChangeBuffers += 1
            return
        }

        guard frames > 0 else { return }
        let sampleCount = frames * channels
        if scratch.count < sampleCount {
            scratch = [Float](repeating: 0, count: sampleCount)
        }

        // `stride` is the distance between consecutive samples of ONE channel: the channel count for
        // an interleaved buffer (where every channel pointer aims into the same block), 1 for a
        // deinterleaved one. Reading through it handles both layouts with one loop.
        let stride = buffer.stride
        if let data = buffer.floatChannelData {
            for channel in 0..<channels {
                let source = data[channel]
                for frame in 0..<frames {
                    scratch[frame * channels + channel] = source[frame * stride]
                }
            }
        } else if let data = buffer.int16ChannelData {
            let scale = Float(1.0 / 32768.0)
            for channel in 0..<channels {
                let source = data[channel]
                for frame in 0..<frames {
                    scratch[frame * channels + channel] = Float(source[frame * stride]) * scale
                }
            }
        } else if let data = buffer.int32ChannelData {
            let scale = Float(1.0 / 2147483648.0)
            for channel in 0..<channels {
                let source = data[channel]
                for frame in 0..<frames {
                    scratch[frame * channels + channel] = Float(source[frame * stride]) * scale
                }
            }
        } else {
            if !loggedUnsupportedEncoding {
                loggedUnsupportedEncoding = true
                Logger.log(logLabel, "Unsupported capture sample encoding (\(format)); dropping buffers")
            }
            return
        }

        let byteCount = sampleCount * MemoryLayout<Float>.size
        scratch.withUnsafeBytes { raw in
            pending.append(raw.baseAddress!.assumingMemoryBound(to: UInt8.self), count: byteCount)
        }
        dataSize += UInt32(byteCount)

        if pending.count >= flushThreshold {
            flushPending()
        }
    }

    private func flushPending() {
        guard !pending.isEmpty else { return }
        fileHandle?.write(pending)
        pending.removeAll(keepingCapacity: true)
    }

    /// Flush remaining bytes and overwrite the placeholder with the real header. Idempotent.
    func finalize() {
        guard let fh = fileHandle else { return }
        flushPending()

        if droppedFormatChangeBuffers > 0 {
            Logger.log(logLabel, "Recording ends early: dropped \(droppedFormatChangeBuffers) "
                + "buffer(s) after a mid-recording capture-format change")
        }

        // Always Float32: `write` converts every buffer. The header's format tag MUST match the
        // actual sample encoding — see `makeWavHeader`'s doc comment for why getting this wrong
        // silently corrupts every sample instead of failing loudly.
        let header = makeWavHeader(
            sampleRate: UInt32(sampleRate),
            channels: UInt16(channelCount),
            bitsPerSample: 32,
            dataSize: dataSize,
            isFloat: true
        )

        fh.seek(toFileOffset: 0)
        fh.write(header)
        try? fh.close()
        fileHandle = nil

        Logger.log("Meeting", "\(logLabel): \(url.lastPathComponent) (\(dataSize) bytes)")
    }
}
