#if BENCH
import Foundation
import BetterVoiceCore
import MLXAudioSTT

/// `--bench-model-download <models-root> [--interrupt-after <seconds>]`: runs the real first-launch
/// download into a scratch folder, then loads and checks it. With `--interrupt-after` it cancels
/// partway and runs again, to prove a resumed download keeps the files it already verified.
enum ModelDownloadBench {
    static func run() async {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: "--bench-model-download"), i + 1 < args.count else {
            print("usage: --bench-model-download <models-root> [--interrupt-after <seconds>]"); return
        }
        let root = URL(fileURLWithPath: args[i + 1], isDirectory: true)
        let downloader = CohereModelDownloader(modelsRoot: root)
        print("target: \(downloader.installDirectory.path)")
        print("installed before: \(await downloader.isInstalled)")

        if let j = args.firstIndex(of: "--interrupt-after"), j + 1 < args.count, let seconds = Double(args[j + 1]) {
            let task = Task { try await downloader.download { _ in } }
            try? await Task.sleep(for: .seconds(seconds))
            print("interrupting at: \(downloader.activity ?? "-")")
            task.cancel()
            let result = await task.result
            print("interrupted: \(String(describing: result))")
            print("installed after interrupt: \(await downloader.isInstalled)")
        }

        let started = CFAbsoluteTimeGetCurrent()
        let last = Box(0.0)
        do {
            try await downloader.download { fraction in
                if fraction - last.value >= 0.1 || fraction >= 1 {
                    last.value = fraction
                    print(String(format: "progress %.0f%%  %@", fraction * 100, downloader.activity ?? ""))
                }
            }
        } catch {
            print("FAIL download: \(error)"); return
        }
        print(String(format: "downloaded in %.1f s", CFAbsoluteTimeGetCurrent() - started))
        print("installed: \(await downloader.isInstalled)")

        do {
            let loadStarted = CFAbsoluteTimeGetCurrent()
            _ = try await CohereTranscribe2Model.fromModelDirectory(downloader.installDirectory)
            print(String(format: "PASS loaded the downloaded model in %.2f s", CFAbsoluteTimeGetCurrent() - loadStarted))
        } catch {
            print("FAIL load: \(error)")
        }
    }
}
#endif
