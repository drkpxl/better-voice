import AppKit
import SwiftUI
import UniformTypeIdentifiers
import BetterVoiceCore

/// Settings, shown by the `Settings` scene.
///
/// Exposes the user's name, the dictation and meeting hotkeys and language/vocabulary options, and
/// the data folders. Saves by reading-modifying-writing each config key, avoiding overwriting
/// keys not managed by this window.
///
/// A fresh view model is built on every window appearance, so reopening always reflects the
/// on-disk (UserDefaults) config. Like every macOS Settings window, changes apply as they're made
/// (text fields after a short pause, everything on close) — there is no Save button.
///
/// v2 trim vs. v1: the meeting-audio controls (audio source, auto-delete, per-meeting save
/// folder) are gone — those config keys are retired. The old "Edit Config File…" is gone too:
/// preferences live in `UserDefaults` now, not an editable JSON file. The support directory
/// (see `SupportDir`) is fixed, so there's no folder picker here either.
struct SettingsRootView: View {
    @State private var viewModel: SettingsViewModel?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Group {
            if let viewModel {
                SettingsContentView(viewModel: viewModel)
            } else {
                Color.clear
            }
        }
        .frame(width: 560, height: 580)
        .onAppear {
            // Accessory apps don't come forward just by opening a window, so the Settings scene
            // (opened via SettingsLink, which has no window id to route through WindowRouter)
            // activates itself here. onDisappear tears the content down, so this re-fires each
            // time Settings is reopened.
            NSApp.activate(ignoringOtherApps: true)
            viewModel = SettingsViewModel()
        }
        .onDisappear {
            viewModel?.flush()
            viewModel = nil
        }
    }
}

// MARK: - ViewModel

// Edits persist on their own: every editable property schedules a debounced `persist()`, and
// closing the window flushes it.
@Observable
@MainActor
final class SettingsViewModel {
    // Label for the local ("me") speaker in transcripts; blank = "You".
    var userName: String { didSet { scheduleSave() } }

    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    var hotkeyDisplayName: String {
        HotKeyConfig.load(from: RuntimeConfig.shared.hotKeyConfig).displayName
    }

    var meetingHotkeyDisplayName: String {
        HotKeyConfig.load(from: RuntimeConfig.shared.meetingHotKeyConfig, fallback: .meetingDefault).displayName
    }

    init() {
        userName = RuntimeConfig.shared.userName ?? ""
    }

    /// Persist shortly after the last edit, so typing in a field doesn't write on every keystroke.
    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.persist()
        }
    }

    /// Persist now (window closing).
    func flush() {
        guard pendingSave != nil else { return }
        pendingSave?.cancel()
        pendingSave = nil
        persist()
    }

    /// Reads-modifies-writes each config key, preserving unmanaged ones.
    func persist() {
        pendingSave = nil
        let name = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        RuntimeConfig.shared.updateTopLevel("user_name", name.isEmpty ? nil : name)
    }

    func openDataFolder() {
        NSWorkspace.shared.open(SupportDir.url)
    }

    /// Opens the folder every finished transcript is saved to, creating it first so the button
    /// works before the first transcript exists.
    func openTranscriptsFolder() {
        NSWorkspace.shared.open(SupportDir.ensureTranscriptsExists())
    }

    /// Imports "from,to" CSV rows into the vocabulary's replacements.
    func importVocabularyCSV() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.commaSeparatedText, .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let count = Vocabulary.shared.importCSV(from: url)
        if count > 0 {
            Notify.warn(t("Vocabulary import"), t("Imported \(count) replacements from \(url.lastPathComponent)."))
        } else {
            Notify.warn(t("Vocabulary import"), t("No \"from,to\" rows found in \(url.lastPathComponent)."))
        }
    }

    func viewLogs() {
        let url = Logger.logDirectory.appendingPathComponent("debug.log")
        if FileManager.default.fileExists(atPath: url.path) {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        } else if FileManager.default.fileExists(atPath: Logger.logDirectory.path) {
            NSWorkspace.shared.open(Logger.logDirectory)
        }
    }
}

// MARK: - SwiftUI View

struct SettingsContentView: View {
    @Bindable var viewModel: SettingsViewModel

    var body: some View {
        TabView {
            Tab(t("General"), systemImage: "gearshape") { generalTab }
            Tab(t("Dictation"), systemImage: "mic") { dictationTab }
            Tab(t("Meetings"), systemImage: "person.2") { meetingsTab }
        }
        .tint(Color.brandAccent)
    }

    // MARK: Tabs

    private var generalTab: some View {
        Form {
            Section {
                LaunchAtLoginToggle()
            }
            Section {
                TextField(t("Your name"), text: $viewModel.userName)
                Text(t("Appears as the speaker label for your own voice in transcripts. Leave blank to use \"You\"."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section(t("Data")) {
                Button(t("Open Transcripts Folder...")) { viewModel.openTranscriptsFolder() }
                Button(t("Open Data Folder...")) { viewModel.openDataFolder() }
                Button(t("View Logs...")) { viewModel.viewLogs() }
            }
        }
        .formStyle(.grouped)
    }

    private var dictationTab: some View {
        Form {
            Section {
                hotkeyRow(t("Dictation hotkey"), viewModel.hotkeyDisplayName)
                Text(t("Tap to start and tap again to stop, or hold while you talk. Esc cancels."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                ImmediateToggle(t("Show live transcript while dictating"), key: "live_preview", default: true)
                ImmediateChoice(t("Live transcript position"), key: "live_preview_position",
                                default: LivePreviewPlacement.default.rawValue,
                                options: [("top", t("Top")), ("middle", t("Middle")), ("bottom", t("Bottom"))])
                ImmediateChoice(t("Live transcript appearance"), key: "live_preview_appearance",
                                default: LivePreviewAppearance.default.rawValue,
                                options: [("system", t("System")), ("light", t("Light")), ("dark", t("Dark"))])
                ImmediateToggle(t("Remove filler words (um, uh)"), key: "strip_fillers", default: true)
            }
            Section(t("Language")) {
                SpeechLanguagePicker()
            }
            Section(t("Vocabulary")) {
                Button(t("Edit Vocabulary...")) { WindowRouter.shared.open(id: WindowID.vocabulary) }
                Button(t("Import Vocabulary CSV...")) { viewModel.importVocabularyCSV() }
                Text(t("Terms fix the spelling and capitalization of names and jargon; replacements fix words the model mishears. Both apply to dictation and meeting transcripts."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private var meetingsTab: some View {
        Form {
            Section {
                hotkeyRow(t("Meeting hotkey"), viewModel.meetingHotkeyDisplayName)
            }
            Section(t("Live recording")) {
                ImmediateToggle(t("Ask to stop after 30 seconds without speech"), key: "ask_to_stop_on_silence", default: true)
                HStack {
                    Text(t("System audio recording"))
                    Spacer()
                    Button(t("Open Settings…")) { PermissionManager.openSettings(for: .systemAudio) }
                }
                Text(t("macOS asks for this permission automatically the first time you start a meeting recording — there's no live status to show here. If a recording comes out silent, allow it in Settings."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }

    private func hotkeyRow(_ title: String, _ display: String) -> some View {
        HStack {
            Text(title)
            Spacer()
            Text(display)
                .foregroundStyle(.secondary)
            Button(t("Change...")) { WindowRouter.shared.open(id: WindowID.hotkey) }
        }
    }
}
