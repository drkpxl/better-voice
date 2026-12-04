import XCTest
@testable import BetterVoiceCore

final class WhisperModelLocatorTests: XCTestCase {

    /// A fake disk: directory path -> entry names.
    private struct FakeDisk: ModelFolderInspecting {
        let folders: [String: [String]]
        func entryNames(inDirectory path: String) -> [String]? { folders[path] }
    }

    private let root = "/models"
    private let good = ["config.json", "model.safetensors", "tokenizer.json", "vocab.json"]

    // MARK: Root

    func testRootDefaultsToOmlxModelsAndExpandsTilde() {
        let root = WhisperModelLocator.modelsRoot(configured: nil, home: "/Users/x", resolveSymlinks: { $0 })
        XCTAssertEqual(root, "/Users/x/.omlx/models")
        XCTAssertEqual(WhisperModelLocator.modelsRoot(configured: "   ", home: "/Users/x", resolveSymlinks: { $0 }), "/Users/x/.omlx/models")
    }

    func testRootUsesConfiguredPathAndResolvesSymlinks() {
        let root = WhisperModelLocator.modelsRoot(
            configured: "~/m",
            home: "/Users/x",
            resolveSymlinks: { $0 == "/Users/x/m" ? "/Volumes/big/models" : $0 }
        )
        XCTAssertEqual(root, "/Volumes/big/models")
        XCTAssertEqual(WhisperModelLocator.modelsRoot(configured: "/abs/path", home: "/h", resolveSymlinks: { $0 }), "/abs/path")
    }

    func testRealSymlinkIsResolvedOnDisk() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("wml-\(UUID().uuidString)")
        let target = base.appendingPathComponent("real")
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        let link = base.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        defer { try? FileManager.default.removeItem(at: base) }

        let resolved = WhisperModelLocator.modelsRoot(configured: link.path)
        XCTAssertEqual(URL(fileURLWithPath: resolved).standardizedFileURL.path, target.resolvingSymlinksInPath().path)
    }

    // MARK: Candidates

    func testCandidates() {
        XCTAssertEqual(WhisperModelLocator.candidateSubfolders(for: .whisperLargeV3Turbo), ["mlx-community/whisper-large-v3-turbo"])
        XCTAssertEqual(
            WhisperModelLocator.candidateSubfolders(for: .whisperLargeV3),
            ["mlx-community/whisper-large-v3-asr-fp16", "mlx-community/whisper-large-v3-fp16"]
        )
        XCTAssertEqual(WhisperModelLocator.candidateSubfolders(for: .parakeet), [])
    }

    // MARK: Locating

    func testTurboFound() {
        let disk = FakeDisk(folders: ["/models/mlx-community/whisper-large-v3-turbo": good])
        XCTAssertEqual(
            WhisperModelLocator.locate(.whisperLargeV3Turbo, root: root, inspector: disk),
            .loadable(path: "/models/mlx-community/whisper-large-v3-turbo")
        )
    }

    func testLargeV3PrefersAsrFp16ThenFallsBackToFp16() {
        let both = FakeDisk(folders: [
            "/models/mlx-community/whisper-large-v3-asr-fp16": good,
            "/models/mlx-community/whisper-large-v3-fp16": good,
        ])
        XCTAssertEqual(WhisperModelLocator.locate(.whisperLargeV3, root: root, inspector: both).path,
                       "/models/mlx-community/whisper-large-v3-asr-fp16")

        let onlySecond = FakeDisk(folders: ["/models/mlx-community/whisper-large-v3-fp16": good])
        XCTAssertEqual(WhisperModelLocator.locate(.whisperLargeV3, root: root, inspector: onlySecond).path,
                       "/models/mlx-community/whisper-large-v3-fp16")

        // A broken first candidate must not hide a working second one.
        let brokenFirst = FakeDisk(folders: [
            "/models/mlx-community/whisper-large-v3-asr-fp16": ["config.json"],
            "/models/mlx-community/whisper-large-v3-fp16": good,
        ])
        XCTAssertEqual(WhisperModelLocator.locate(.whisperLargeV3, root: root, inspector: brokenFirst).path,
                       "/models/mlx-community/whisper-large-v3-fp16")
    }

    func testEachProblemIsReported() {
        func problem(_ names: [String]?) -> WhisperModelLocator.Problem? {
            let disk = FakeDisk(folders: names.map { ["/models/mlx-community/whisper-large-v3-turbo": $0] } ?? [:])
            guard case .unavailable(let searched) = WhisperModelLocator.locate(.whisperLargeV3Turbo, root: root, inspector: disk) else { return nil }
            return searched.first?.problem
        }
        XCTAssertEqual(problem(nil), .folderMissing)
        XCTAssertEqual(problem(["model.safetensors", "tokenizer.json"]), .noConfig)
        XCTAssertEqual(problem(["config.json", "weights.npz", "tokenizer.json"]), .noWeights)
        XCTAssertEqual(problem(["config.json", "weights.safetensors"]), .noTokenizer)
    }

    func testNpzOnlyFolderIsNotLoadable() {
        let disk = FakeDisk(folders: ["/models/mlx-community/whisper-large-v3-asr-fp16": ["config.json", "weights.npz", "tokenizer.json"]])
        XCTAssertFalse(WhisperModelLocator.locate(.whisperLargeV3, root: root, inspector: disk).isLoadable)
    }

    func testUnavailableDescriptionNamesEveryFolderSearched() {
        let location = WhisperModelLocator.locate(.whisperLargeV3, root: root, inspector: FakeDisk(folders: [:]))
        XCTAssertFalse(location.isLoadable)
        let text = location.searchedDescription
        XCTAssertTrue(text.contains("/models/mlx-community/whisper-large-v3-asr-fp16"))
        XCTAssertTrue(text.contains("/models/mlx-community/whisper-large-v3-fp16"))
        XCTAssertTrue(text.contains("folder not found"))
    }

    func testParakeetHasNoWhisperFolder() {
        let location = WhisperModelLocator.locate(.parakeet, root: root, inspector: FakeDisk(folders: [:]))
        XCTAssertFalse(location.isLoadable)
    }
}
