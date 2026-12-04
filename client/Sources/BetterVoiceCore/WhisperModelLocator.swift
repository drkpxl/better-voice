import Foundation

/// The one thing `WhisperModelLocator` needs from the file system, so the decision "is this folder a
/// loadable Whisper model" unit-tests without touching a disk.
public protocol ModelFolderInspecting: Sendable {
    /// Names (not paths) of the entries directly inside `path`, or nil when `path` is not a readable
    /// directory.
    func entryNames(inDirectory path: String) -> [String]?
}

/// The real thing: `FileManager`, following symlinks (a models root is routinely a symlink, and so
/// can a model folder inside it).
public struct DiskModelFolderInspector: ModelFolderInspecting {
    public init() {}

    public func entryNames(inDirectory path: String) -> [String]? {
        try? FileManager.default.contentsOfDirectory(atPath: path)
    }
}

/// Where the Whisper model folders live and whether a given one can be loaded.
///
/// There is deliberately **no download** for Whisper: the weights are read in place from the folder
/// oMLX uses (`~/.omlx/models`, a symlink to the owner's model directory), so "installed" means
/// "somebody already put the files there". This type answers that question and, when the answer is
/// no, says exactly which folders it looked in, because that string is the whole error message the
/// user gets.
public enum WhisperModelLocator {

    /// Where the models root points until the user chooses another folder. oMLX's standard model
    /// directory.
    public static let defaultModelsRoot = "~/.omlx/models"

    // MARK: - Root

    /// The models root to search: the configured path (blank counts as unset), `~` expanded and
    /// symlinks resolved.
    ///
    /// Symlinks are resolved here rather than left to the loader because the path is also shown in
    /// Settings and error text, and a path that visibly leads somewhere real is easier to act on.
    ///
    /// - Parameters:
    ///   - configured: the persisted setting, or nil.
    ///   - home: the user's home directory, for `~`.
    ///   - resolveSymlinks: injectable for tests; the default resolves on disk.
    public static func modelsRoot(
        configured: String?,
        home: String = NSHomeDirectory(),
        resolveSymlinks: (String) -> String = { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }
    ) -> String {
        let trimmed = configured?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = trimmed.isEmpty ? defaultModelsRoot : trimmed
        return resolveSymlinks(expandTilde(raw, home: home))
    }

    static func expandTilde(_ path: String, home: String) -> String {
        if path == "~" { return home }
        if path.hasPrefix("~/") { return home + "/" + path.dropFirst(2) }
        return path
    }

    // MARK: - Candidates

    /// Subfolders of the models root that may hold `kind`'s weights, most preferred first. Empty for
    /// engines that are not Whisper.
    ///
    /// large-v3 lists two because the same model circulates under two repo names; the `-mlx` repo
    /// is NOT listed since it ships `weights.npz`, which the loader cannot read.
    public static func candidateSubfolders(for kind: SpeechEngineKind) -> [String] {
        switch kind {
        case .parakeet:
            return []
        case .whisperLargeV3:
            return ["mlx-community/whisper-large-v3-asr-fp16", "mlx-community/whisper-large-v3-fp16"]
        case .whisperLargeV3Turbo:
            return ["mlx-community/whisper-large-v3-turbo"]
        }
    }

    // MARK: - Locating

    /// Why one candidate folder cannot be loaded.
    public enum Problem: Sendable, Equatable {
        case folderMissing
        case noConfig
        case noWeights
        /// `tokenizer.json` is absent. Without it the loader falls back to downloading the tokenizer
        /// from the network (and ignores offline switches), which this app must never do silently, so
        /// the folder is refused instead.
        case noTokenizer

        public var summary: String {
            switch self {
            case .folderMissing: return "folder not found"
            case .noConfig: return "no config.json"
            case .noWeights: return "no .safetensors weights"
            case .noTokenizer: return "no tokenizer.json"
            }
        }
    }

    public struct Candidate: Sendable, Equatable {
        public let path: String
        /// Nil when the folder is loadable.
        public let problem: Problem?
    }

    public enum Location: Sendable, Equatable {
        /// The first candidate that is loadable.
        case loadable(path: String)
        /// None were; every candidate that was looked at, with its problem.
        case unavailable(searched: [Candidate])

        public var isLoadable: Bool {
            if case .loadable = self { return true }
            return false
        }

        /// The loadable folder, if any.
        public var path: String? {
            if case .loadable(let path) = self { return path }
            return nil
        }

        /// "Looked in /a/b (folder not found), /a/c (no config.json)" for logs and error text.
        public var searchedDescription: String {
            switch self {
            case .loadable(let path):
                return path
            case .unavailable(let searched):
                if searched.isEmpty { return "(no model folders defined for this engine)" }
                return searched
                    .map { "\($0.path) (\($0.problem?.summary ?? "ok"))" }
                    .joined(separator: ", ")
            }
        }
    }

    /// Find a loadable model folder for `kind` under `root` (already symlink-resolved; see
    /// `modelsRoot`).
    ///
    /// A folder is loadable when it has `config.json`, at least one `.safetensors` file and
    /// `tokenizer.json` (see `Problem.noTokenizer` for why the last one counts).
    public static func locate(
        _ kind: SpeechEngineKind,
        root: String,
        inspector: any ModelFolderInspecting = DiskModelFolderInspector()
    ) -> Location {
        let candidates = candidateSubfolders(for: kind).map { sub -> Candidate in
            let path = (root as NSString).appendingPathComponent(sub)
            return Candidate(path: path, problem: problem(ofFolder: path, inspector: inspector))
        }
        if let ok = candidates.first(where: { $0.problem == nil }) {
            return .loadable(path: ok.path)
        }
        return .unavailable(searched: candidates)
    }

    static func problem(ofFolder path: String, inspector: any ModelFolderInspecting) -> Problem? {
        guard let names = inspector.entryNames(inDirectory: path) else { return .folderMissing }
        if !names.contains("config.json") { return .noConfig }
        if !names.contains(where: { $0.hasSuffix(".safetensors") }) { return .noWeights }
        if !names.contains("tokenizer.json") { return .noTokenizer }
        return nil
    }
}
