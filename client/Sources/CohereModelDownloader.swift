import CryptoKit
import Foundation
import Synchronization
import BetterVoiceCore

/// Downloads the speech model on first launch, from Hugging Face, pinned to the commit in
/// `ModelManifest.cohereTranscribe2Nano`.
///
/// Not bundled and not hosted by us: the app stays a small download and we pay nothing to serve a
/// 560 MB model to every new user. Pinned rather than "latest" so a change upstream can never reach
/// installed copies untested.
///
/// **Layout.** Files land in `<Models>/<folder>.partial/` as each one downloads and passes its
/// SHA-256 check. When all are in, a marker naming the revision is written and the staging folder
/// is renamed to `<Models>/<folder>/` in one move, so a half-finished download can never be mistaken
/// for an install. A quit or a dropped connection keeps the verified files in staging; the next run
/// re-checks them and fetches only what is missing.
///
/// **Channels.** Release builds keep the model under `Application Support/BetterVoice2/Models`, dev
/// builds under `BetterVoice2-Dev/Models`, so a dev run can never disturb the release install.
final class CohereModelDownloader: AsrModelDownloader {

    let manifest: ModelManifest
    let installDirectory: URL
    private var stagingDirectory: URL {
        installDirectory.deletingLastPathComponent().appendingPathComponent(manifest.folderName + ".partial", isDirectory: true)
    }

    private let activityLabel = Mutex<String?>(nil)

    init(manifest: ModelManifest = .cohereTranscribe2Nano, modelsRoot: URL? = nil) {
        self.manifest = manifest
        self.installDirectory = (modelsRoot ?? Self.defaultModelsRoot).appendingPathComponent(manifest.folderName, isDirectory: true)
    }

    static var defaultModelsRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let isDev = Bundle.main.bundleIdentifier?.hasSuffix(".dev") ?? false
        return base.appendingPathComponent(isDev ? "BetterVoice2-Dev" : "BetterVoice2", isDirectory: true)
            .appendingPathComponent("Models", isDirectory: true)
    }

    /// "Downloading speech model: 120 of 568 MB", or nil when nothing is downloading.
    var activity: String? { activityLabel.withLock { $0 } }

    // MARK: - AsrModelDownloader

    var isInstalled: Bool {
        get async { Self.isInstalled(manifest, at: installDirectory) }
    }

    static func isInstalled(_ manifest: ModelManifest, at directory: URL) -> Bool {
        manifest.isInstalled(
            size: { path in
                let attrs = try? FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent(path).path)
                return (attrs?[.size] as? NSNumber)?.int64Value
            },
            marker: { try? String(contentsOf: directory.appendingPathComponent(ModelManifest.markerName), encoding: .utf8) }
        )
    }

    func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        defer { activityLabel.withLock { $0 = nil } }
        let fm = FileManager.default
        try fm.createDirectory(at: stagingDirectory, withIntermediateDirectories: true)

        let total = manifest.totalBytes
        var verified = Set<String>()
        var done: Int64 = 0
        for file in manifest.files {
            let staged = stagingDirectory.appendingPathComponent(file.path)
            guard Self.size(of: staged) == file.size else { continue }
            if (try? Self.sha256(of: staged)) == file.sha256 {
                verified.insert(file.path)
                done += file.size
            } else {
                try? fm.removeItem(at: staged)
            }
        }
        if !verified.isEmpty {
            Logger.log("ASR", "Resuming speech model download: \(verified.count) of \(manifest.files.count) files already verified")
        }
        report(done, of: total, progress)

        for file in manifest.remaining(verified: verified) {
            try Task.checkCancellation()
            let destination = stagingDirectory.appendingPathComponent(file.path)
            try fm.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            let base = done
            try await fetch(file, to: destination) { received in
                self.report(base + min(received, file.size), of: total, progress)
            }
            done += file.size
            report(done, of: total, progress)
        }

        try manifest.revision.write(to: stagingDirectory.appendingPathComponent(ModelManifest.markerName), atomically: true, encoding: .utf8)
        if fm.fileExists(atPath: installDirectory.path) { try fm.removeItem(at: installDirectory) }
        try fm.moveItem(at: stagingDirectory, to: installDirectory)
        Logger.log("ASR", "Speech model installed at \(installDirectory.path) (revision \(manifest.revision.prefix(7)))")
    }

    func removeCachedModels() async throws {
        let fm = FileManager.default
        for url in [installDirectory, stagingDirectory] where fm.fileExists(atPath: url.path) {
            try fm.removeItem(at: url)
        }
    }

    // MARK: - One file

    /// Fetch one file, check its size and SHA-256, then move it into place. Three attempts: a
    /// flaky connection should not cost the user a manual retry.
    private func fetch(_ file: ModelManifest.File, to destination: URL, received: @escaping @Sendable (Int64) -> Void) async throws {
        var lastError: Error = URLError(.unknown)
        for attempt in 1...3 {
            try Task.checkCancellation()
            do {
                let temp = try await Self.downloadFile(manifest.url(for: file), received: received)
                defer { try? FileManager.default.removeItem(at: temp) }
                guard Self.size(of: temp) == file.size else {
                    throw TranscriptionError.modelUnavailable("\(file.path): expected \(file.size) bytes, got \(Self.size(of: temp) ?? -1)")
                }
                let digest = try Self.sha256(of: temp)
                guard digest == file.sha256 else {
                    throw TranscriptionError.modelUnavailable("\(file.path): checksum mismatch")
                }
                if FileManager.default.fileExists(atPath: destination.path) { try FileManager.default.removeItem(at: destination) }
                try FileManager.default.moveItem(at: temp, to: destination)
                return
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                lastError = error
                Logger.log("ASR", "Speech model download of \(file.path) failed (attempt \(attempt) of 3): \(error)")
                if attempt < 3 { try await Task.sleep(for: .seconds(Double(attempt) * 2)) }
            }
        }
        throw lastError
    }

    /// A download task wrapped for async use, with its byte count polled for progress and task
    /// cancellation forwarded. Returns the file moved out of URLSession's temporary location (which
    /// is deleted as soon as the completion handler returns).
    private static func downloadFile(_ url: URL, received: @escaping @Sendable (Int64) -> Void) async throws -> URL {
        let box = Mutex<URLSessionDownloadTask?>(nil)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
                let task = URLSession.shared.downloadTask(with: url) { location, response, error in
                    if let error { continuation.resume(throwing: error); return }
                    guard let location, let http = response as? HTTPURLResponse else {
                        continuation.resume(throwing: URLError(.badServerResponse)); return
                    }
                    guard http.statusCode == 200 else {
                        continuation.resume(throwing: TranscriptionError.modelUnavailable("HTTP \(http.statusCode) for \(url.lastPathComponent)")); return
                    }
                    let kept = FileManager.default.temporaryDirectory.appendingPathComponent("bv-model-\(UUID().uuidString)")
                    do {
                        try FileManager.default.moveItem(at: location, to: kept)
                        continuation.resume(returning: kept)
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
                box.withLock { $0 = task }
                task.resume()
                Task {
                    while task.state == .running || task.state == .suspended {
                        received(task.countOfBytesReceived)
                        try? await Task.sleep(for: .milliseconds(250))
                    }
                }
            }
        } onCancel: {
            box.withLock { $0?.cancel() }
        }
    }

    // MARK: - Helpers

    private func report(_ done: Int64, of total: Int64, _ progress: @Sendable (Double) -> Void) {
        let fraction = total > 0 ? Double(done) / Double(total) : 0
        progress(fraction)
        let mb = { (bytes: Int64) in Int((Double(bytes) / 1_000_000).rounded()) }
        let label = t("Downloading speech model: \(mb(done)) of \(mb(total)) MB")
        activityLabel.withLock { $0 = label }
    }

    static func size(of url: URL) -> Int64? {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value
    }

    /// Streaming SHA-256, 8 MB at a time, so hashing the weights never holds 560 MB in memory.
    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 8 << 20), !chunk.isEmpty {
            hasher.update(data: chunk)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
