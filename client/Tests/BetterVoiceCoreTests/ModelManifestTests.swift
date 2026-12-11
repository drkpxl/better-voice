import XCTest
@testable import BetterVoiceCore

final class ModelManifestTests: XCTestCase {

    private let manifest = ModelManifest(
        repo: "owner/model-8bit",
        revision: "abc123",
        folderName: "model-8bit",
        files: [
            .init(path: "config.json", size: 10, sha256: "aa"),
            .init(path: "sub/tokenizer.json", size: 20, sha256: "bb"),
        ]
    )

    func testURLIsPinnedToTheRevisionNotABranch() {
        XCTAssertEqual(
            manifest.url(for: manifest.files[1]).absoluteString,
            "https://huggingface.co/owner/model-8bit/resolve/abc123/sub/tokenizer.json"
        )
    }

    func testInstalledNeedsTheMarkerForThisRevisionAndEverySize() {
        let sizes = ["config.json": Int64(10), "sub/tokenizer.json": 20]
        XCTAssertTrue(manifest.isInstalled(size: { sizes[$0] }, marker: { "abc123\n" }))
        XCTAssertFalse(manifest.isInstalled(size: { sizes[$0] }, marker: { "older" }), "another pin is not this install")
        XCTAssertFalse(manifest.isInstalled(size: { sizes[$0] }, marker: { nil }), "no marker means the download never finished")
    }

    func testTruncatedOrMissingFileIsNotInstalled() {
        XCTAssertFalse(manifest.isInstalled(size: { $0 == "config.json" ? 10 : 19 }, marker: { "abc123" }))
        XCTAssertFalse(manifest.isInstalled(size: { $0 == "config.json" ? 10 : nil }, marker: { "abc123" }))
    }

    func testRemainingSkipsVerifiedFiles() {
        XCTAssertEqual(manifest.remaining(verified: ["config.json"]).map(\.path), ["sub/tokenizer.json"])
        XCTAssertEqual(manifest.remaining(verified: []).count, 2)
    }

    func testCoherePinIsCompleteAndConsistent() {
        let cohere = ModelManifest.cohereTranscribe2Nano
        XCTAssertEqual(cohere.revision.count, 40)
        XCTAssertTrue(cohere.files.allSatisfy { $0.sha256.count == 64 && $0.size > 0 })
        for required in ["config.json", "model.safetensors", "tokenizer.json", "alignment_tokenizer/tokenizer.json"] {
            XCTAssertTrue(cohere.files.contains { $0.path == required }, required)
        }
        XCTAssertEqual(Set(cohere.files.map(\.path)).count, cohere.files.count)
        XCTAssertGreaterThan(cohere.totalBytes, 560_000_000)
    }
}
