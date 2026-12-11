import Foundation

/// The exact files of a model pinned to one Hugging Face commit, with sizes and SHA-256 checksums.
///
/// The app downloads its speech model on first launch from Hugging Face, never "latest": a pinned
/// commit means every install runs the model the release was tested with, a change upstream cannot
/// break installed copies, and a damaged or swapped file is caught by its checksum before it is
/// loaded. Moving to a newer model is an app update that changes the pin.
public struct ModelManifest: Sendable, Equatable {

    public struct File: Sendable, Equatable {
        /// Path inside the repo, which is also the path inside the installed folder.
        public let path: String
        public let size: Int64
        /// Lowercase hex SHA-256 of the file's bytes.
        public let sha256: String

        public init(path: String, size: Int64, sha256: String) {
            self.path = path
            self.size = size
            self.sha256 = sha256
        }
    }

    /// `owner/name` on Hugging Face.
    public let repo: String
    /// Full commit hash the files are pinned to.
    public let revision: String
    /// Folder name the model installs under, kept stable across pins so dev fallbacks still match.
    public let folderName: String
    public let files: [File]

    public init(repo: String, revision: String, folderName: String, files: [File]) {
        self.repo = repo
        self.revision = revision
        self.folderName = folderName
        self.files = files
    }

    public var totalBytes: Int64 { files.reduce(0) { $0 + $1.size } }

    /// `https://huggingface.co/<repo>/resolve/<revision>/<path>`: the pinned file, never a branch.
    public func url(for file: File) -> URL {
        var url = URL(string: "https://huggingface.co")!
        for part in repo.split(separator: "/") { url.appendPathComponent(String(part)) }
        url.appendPathComponent("resolve")
        url.appendPathComponent(revision)
        for part in file.path.split(separator: "/") { url.appendPathComponent(String(part)) }
        return url
    }

    /// The marker written last into a finished install; its contents are the revision.
    public static let markerName = ".bettervoice-revision"

    /// Whether a folder holds this exact pin: the marker names this revision and every file is
    /// present at its expected size. Checksums are verified once at download, not on every launch
    /// (hashing 560 MB on each start would cost seconds); sizes catch truncation cheaply.
    ///
    /// `size(path)` returns the size of the file at a path relative to the folder, or nil if it is
    /// missing; `marker()` returns the marker's contents or nil. Both are injected so this stays
    /// pure and testable.
    public func isInstalled(size: (String) -> Int64?, marker: () -> String?) -> Bool {
        guard marker()?.trimmingCharacters(in: .whitespacesAndNewlines) == revision else { return false }
        return files.allSatisfy { size($0.path) == $0.size }
    }

    /// Files still to fetch, given which ones were already downloaded and verified in the staging
    /// folder. Lets an interrupted first download resume at file granularity instead of starting
    /// the 560 MB weights over because a small JSON file was missing.
    public func remaining(verified: Set<String>) -> [File] {
        files.filter { !verified.contains($0.path) }
    }
}

public extension ModelManifest {
    /// Cohere Transcribe 2 Nano, 8-bit MLX conversion, as tested for Better Voice 2.0.
    static let cohereTranscribe2Nano = ModelManifest(
        repo: "mlx-community/cohere-transcribe-2.0-nano-8bit",
        revision: "a672c2ff33b580749bd81473b4526a1a0b021e9f",
        folderName: "cohere-transcribe-2.0-nano-8bit",
        files: [
            File(path: "config.json", size: 2_422, sha256: "1d19bb6e8606415cc7471971fc8dd9fb06793167c2205a926584f1e98a73bc59"),
            File(path: "generation_config.json", size: 250, sha256: "66f1c7bee7c16a0ec29b660a9c178693aa3aebc527b5b49491eae5485f947bf4"),
            File(path: "processor_config.json", size: 1_187, sha256: "c6b8badb39b4621af0348edf9c2fca088ff178d8b6e664933c5023ced493b773"),
            File(path: "special_tokens_map.json", size: 4_086, sha256: "d385b32b139031cd70ae6d5010b6ad47803e4e5e672418a8e2a10353eddb09bf"),
            File(path: "tokenizer.json", size: 1_816_684, sha256: "e1d0e811976d86979b8d4320d26b52c626b45588b1d9bb39846613bdb054fee5"),
            File(path: "tokenizer_config.json", size: 4_238, sha256: "9acb489676f6933e83f121cb0974d1f055b283dca5b7bf7c99cc647c7942abc3"),
            File(path: "chat_template.jinja", size: 1_921, sha256: "54a355aeca36937a3152140f93316847497717c68bdcbd534ec0db154812746c"),
            File(path: "model.safetensors.index.json", size: 121_012, sha256: "dec1badb7abe7cf7402daba85a426daafcfda7ca8c437b697013c9235f35dc74"),
            File(path: "alignment_tokenizer/tokenizer.json", size: 1_639_617, sha256: "f8cc0473d6eddf38289a2084c3a12bbf211911ff95819fe5f3ee43c113bb1587"),
            File(path: "alignment_tokenizer/tokenizer_config.json", size: 269, sha256: "0c661b8af99274bf302673793b8e85ae90050d330a8be42cf121f61c64c75f68"),
            File(path: "model.safetensors", size: 564_756_357, sha256: "f2f6c7d47702ff49b4b17d94f1876d92e136d6abfd74cc2364ddf0769764790f"),
        ]
    )
}
