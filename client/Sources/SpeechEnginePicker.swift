import AppKit
import SwiftUI
import BetterVoiceCore

/// The speech-engine choice in Settings → General: Parakeet or one of the two Whisper models.
///
/// Applies immediately, like the language picker: the engine is what the *next* dictation or
/// recording uses, not a draft held for a Save button. Whisper models are read in place from the
/// models folder (no download), so an engine whose folder is not loadable is shown as not installed,
/// cannot be picked, and the caption says exactly which folders were looked in.
struct SpeechEnginePicker: View {
    @State private var selected = SpeechEngines.selectedKind
    @State private var availability: [SpeechEngineKind: WhisperModelLocator.Location] = [:]
    @State private var root = WhisperModels.root()
    @State private var usesDefaultRoot = RuntimeConfig.shared.whisperModelsRoot == nil

    /// Fastest first.
    private static let order: [SpeechEngineKind] = [.parakeet, .whisperLargeV3Turbo, .whisperLargeV3]

    var body: some View {
        Group {
            pickerRows
        }
        .onAppear(perform: refresh)
    }

    @ViewBuilder
    private var pickerRows: some View {
        Picker(selection: Binding(get: { selected }, set: choose)) {
            ForEach(Self.order) { kind in
                Text(label(for: kind))
                    .tag(kind)
                    .disabled(!isInstalled(kind) && kind != selected)
            }
        } label: {
            Text(t("Speech engine"))
        }
        .pickerStyle(.radioGroup)

        Text(guidance(for: selected))
            .font(.caption)
            .foregroundStyle(.secondary)

        // One line per Whisper model that is missing, naming where it was looked for.
        ForEach(Self.order.filter { $0.isWhisper && !isInstalled($0) }) { kind in
            Text(t("\(kind.displayName) is not installed. Looked in: \(availability[kind]?.searchedDescription ?? "")"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }

        LabeledContent(t("Whisper models folder")) {
            HStack {
                Text(root)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .textSelection(.enabled)
                Button(t("Choose...")) { chooseFolder() }
                if !usesDefaultRoot {
                    Button(t("Use Default")) { setRoot(nil) }
                }
            }
        }
        Text(t("Whisper reads its models from this folder (the same one oMLX uses) and does not download them. Models stay in memory while their engine is selected."))
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    // MARK: Actions

    private func choose(_ kind: SpeechEngineKind) {
        guard kind != selected, isInstalled(kind) else { return }
        selected = kind
        SpeechEngines.select(kind)
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = t("Choose")
        panel.message = t("Choose the folder that contains mlx-community/whisper-large-v3-turbo and the other Whisper model folders.")
        panel.directoryURL = URL(fileURLWithPath: root, isDirectory: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setRoot(url.path)
    }

    /// Persist a new models folder (nil = default), release any loaded Whisper model (it came from
    /// the old folder), and re-evaluate what is installed.
    private func setRoot(_ path: String?) {
        RuntimeConfig.shared.updateTopLevel("models_root", path)
        for kind in SpeechEngineKind.allCases where kind.isWhisper {
            let engine = SpeechEngines.engine(for: kind)
            Task { await engine.unload() }
        }
        refresh()
        // Re-warm and re-watch the selected engine: it may have just become (un)available.
        SpeechEngines.onSelectionChange?()
    }

    private func refresh() {
        root = WhisperModels.root()
        usesDefaultRoot = RuntimeConfig.shared.whisperModelsRoot == nil
        selected = SpeechEngines.selectedKind
        var next: [SpeechEngineKind: WhisperModelLocator.Location] = [:]
        for kind in SpeechEngineKind.allCases where kind.isWhisper {
            next[kind] = WhisperModels.location(for: kind)
        }
        availability = next
    }

    // MARK: Text

    private func isInstalled(_ kind: SpeechEngineKind) -> Bool {
        // Parakeet fetches its own models on first use, so it is always selectable.
        kind.isWhisper ? (availability[kind]?.isLoadable ?? false) : true
    }

    private func label(for kind: SpeechEngineKind) -> String {
        isInstalled(kind) ? kind.displayName : t("\(kind.displayName) (not installed)")
    }

    private func guidance(for kind: SpeechEngineKind) -> String {
        switch kind {
        case .parakeet:
            return t("Parakeet: the fastest, and it times every word. Downloads its model on first use.")
        case .whisperLargeV3:
            return t("Whisper large-v3: the slowest, with the most detailed punctuation. Times sentences, not words.")
        case .whisperLargeV3Turbo:
            return t("Whisper large-v3 turbo: in between, much faster than large-v3 with nearly the same wording. Times sentences, not words.")
        }
    }
}
