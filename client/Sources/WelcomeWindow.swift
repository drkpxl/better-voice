import AppKit
import Combine
import SwiftUI
import BetterVoiceCore

/// First-launch onboarding root, shown by the `Window(id: WindowID.welcome)` scene.
///
/// A paged wizard (`WizardStep`) — one idea per screen, Back/Continue navigation, a progress
/// indicator — that introduces the app, requests the privacy permissions, shows the speech model
/// download, and collects the user's name and vocabulary. Shown automatically on first
/// launch (see AppDelegate / `RuntimeConfig.onboardingVersion`, routed via `WindowRouter`) and
/// reachable anytime from the menu's "Welcome / Setup Guide". A fresh view model is built per
/// appearance, matching the old per-`show()` singleton behavior.
struct WelcomeRootView: View {
    @State private var viewModel: WelcomeViewModel?
    @Environment(\.dismiss) private var dismiss

    static let windowSize = CGSize(width: 600, height: 620)

    var body: some View {
        Group {
            if let viewModel {
                WelcomeContentView(viewModel: viewModel)
            } else {
                Color.clear
            }
        }
        .frame(width: Self.windowSize.width, height: Self.windowSize.height)
        .onAppear {
            let vm = WelcomeViewModel()
            vm.onComplete = { dismiss() }
            viewModel = vm
        }
        .onDisappear { viewModel = nil }
    }
}

// MARK: - ViewModel

// Commit-semantics rule: Welcome (here) persists each field immediately (on submit / on leaving
// its step), like Settings, which applies changes as they are made.
@Observable
@MainActor
final class WelcomeViewModel {
    /// Bump this when onboarding changes enough to re-show it to existing users.
    /// Compared against `RuntimeConfig.onboardingVersion` in AppDelegate.
    ///
    /// Deliberately NOT bumped when the model-server, Personal Context and Apple Notes steps were
    /// removed: people who already finished onboarding have nothing new to learn from it, and must
    /// not be walked through it again because screens disappeared.
    static let currentOnboardingVersion = 4

    /// Live permission state comes from the `PermissionStore` (by default the shared single source
    /// of truth, same instance as the menu bar) — not bools mirrored into this VM. Onboarding reads
    /// `permissions.accessibility` (hotkey + typing) and `.microphone`; System Audio Recording is
    /// just-in-time, the first time a meeting recording starts. Injectable so a preview/test can
    /// drive the wizard with a fake-probe store instead of this machine's live TCC state.
    let permissions: PermissionStore

    /// The user's display name — prefilled from the Mac account name when the config has none —
    /// used to label the user's own voice in transcripts instead of "You"
    /// (`RuntimeConfig.userName`).
    var userName: String

    /// One term per line for the Vocabulary step, prefilled from the existing `vocabulary.md`
    /// terms. Optional/skippable — see `persistVocabulary()`.
    var vocabularyText: String

    var onComplete: (() -> Void)?

    var hotkeyDisplayName: String {
        HotKeyConfig.load(from: RuntimeConfig.shared.hotKeyConfig).displayName
    }

    /// The meeting hotkey's live display string, for the `doneStep` recap's "Record a meeting"
    /// column. Falls back to `.meetingDefault` the same way `HotKeyRootView`/`SettingsViewModel`
    /// do, so a pre-second-hotkey install still shows a real value instead of "Unknown".
    var meetingHotkeyDisplayName: String {
        HotKeyConfig.load(from: RuntimeConfig.shared.meetingHotKeyConfig, fallback: .meetingDefault).displayName
    }

    init(permissions: PermissionStore = .shared) {
        self.permissions = permissions
        userName = RuntimeConfig.shared.userName ?? NSFullUserName()
        vocabularyText = Vocabulary.shared.terms.joined(separator: "\n")
        refreshStatuses()
    }

    /// Re-reads live permission state (granted toggles out-of-process when the user acts in
    /// System Settings, so the view polls this on a timer while open).
    /// The speech model's download state, for the onboarding step that shows it.
    var asrPhase: AsrModelPhase = .notInstalled
    var asrActivity: String?

    /// Free space on the volume the model downloads to, if it's tight (under ~1 GB), else nil.
    var lowDiskWarning: String? {
        let home = URL(fileURLWithPath: NSHomeDirectory())
        guard let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
            .volumeAvailableCapacityForImportantUsage, free < 1_000_000_000 else { return nil }
        let size = ByteCountFormatter.string(fromByteCount: free, countStyle: .file)
        return t("Only \(size) free. The speech model needs about 600 MB.")
    }

    /// Start (or retry) the speech model download. Idempotent; progress shows via `asrPhase`.
    func prepareSpeechModel() {
        Task {
            do { try await SpeechEngines.current.prepare() } catch {
                Logger.log("Welcome", "Speech model download failed: \(error)")
            }
        }
    }

    func refreshStatuses() {
        permissions.refresh()
        Task {
            let engine = SpeechEngines.current
            asrPhase = await engine.phase
            asrActivity = engine.activity
        }

        // The hotkey's active CGEventTap is gated by Accessibility and is created at launch; if
        // Accessibility wasn't granted then, creation failed and the hotkey is dead. Heal it the
        // instant the grant is visible here so dictation works immediately — no app restart needed.
        // Level-based (not a was/now edge): the store is shared, so the menu bar or the activation
        // observer may already have consumed the flip before this poll tick sees it.
        GlobalHotKey.shared.restartIfNeeded(accessibilityGranted: permissions.accessibility)
    }

    func grantAccessibility() {
        // checkAccessibility() fires the system consent dialog, but ONLY while the app has no
        // Accessibility decision on record — once unchecked/removed in the pane, it's a silent
        // no-op, and there is no API to tell the two apart. So also open the pane whenever the
        // permission isn't granted: an Accessibility grant always ends with the user toggling the
        // app in System Settings anyway (the dialog itself just routes there), and this way the
        // prominent "Grant Access" button never appears to do nothing.
        if !PermissionManager.checkAccessibility() {
            PermissionManager.openSettings(for: .accessibility)
        }
        refreshStatuses()
    }

    func grantMicrophone() {
        Task {
            // checkMicrophone() prompts when undetermined and deep-links to the Microphone pane
            // when previously denied (requestAccess is a silent no-op then).
            _ = await PermissionManager.checkMicrophone()
            refreshStatuses()
        }
    }

    func openSettings(for kind: PermissionKind) { PermissionManager.openSettings(for: kind) }

    /// Persists the name field (trimmed; empty clears back to the "You" fallback). Called on
    /// `Return` in the field and again as a safety net in `complete()`.
    func persistUserName() {
        let trimmed = userName.trimmingCharacters(in: .whitespacesAndNewlines)
        RuntimeConfig.shared.updateTopLevel("user_name", trimmed.isEmpty ? nil : trimmed)
    }

    /// Splits the Vocabulary step's free text into one term per line — stripping a leading
    /// "- " in case the user pasted a bulleted list — and merges them additively into
    /// `vocabulary.md` via `Vocabulary.addTerms`, matching the file's one-term-per-line
    /// convention (see `renderVocabularyMarkdown`).
    func persistVocabulary() {
        let lines = vocabularyText
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { line -> String in
                var s = line.trimmingCharacters(in: .whitespaces)
                if s.hasPrefix("- ") { s.removeFirst(2) }
                return s
            }
            .filter { !$0.isEmpty }
        guard !lines.isEmpty else { return }
        Vocabulary.shared.ensureCreated()
        Vocabulary.shared.addTerms(lines)
    }

    func complete() {
        persistUserName()
        persistVocabulary()
        RuntimeConfig.shared.updateTopLevel("onboarding_version", Self.currentOnboardingVersion)
        WindowRouter.shared.open(id: WindowID.main)
        onComplete?()
    }
}

// MARK: - Wizard steps

/// One screen per step, driving `WelcomeContentView`'s paged layout — order is the onboarding
/// flow order, and `CaseIterable` powers the progress dots. Vocabulary is optional (see
/// `WelcomeContentView.footer` / `WelcomeViewModel.complete()`): Continue always advances past it,
/// and `complete()` persists whatever was entered as a safety net regardless of which step last
/// called its own persist method.
private enum WizardStep: Int, CaseIterable {
    case welcome
    case permAccessibility   // Accessibility — powers BOTH the global hotkey (active event tap) AND typing at the cursor
    case permMic             // Microphone
    case speechModel         // the one-time ~570 MB Cohere download, visible instead of silent
    case vocabulary
    case done
}

// MARK: - SwiftUI View

struct WelcomeContentView: View {
    @Bindable var viewModel: WelcomeViewModel
    @State private var step: WizardStep = .welcome

    private let pollTimer = Timer.publish(every: 1.5, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 0) {
            progressDots
                .padding(.top, 22)
                .padding(.bottom, 4)

            Group {
                switch step {
                case .welcome: welcomeStep
                case .permAccessibility: permAccessibilityStep
                case .permMic: permMicStep
                case .speechModel: speechModelStep
                case .vocabulary: vocabularyStep
                case .done: doneStep
                }
            }
            .padding(.horizontal, 36)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(step)
            .transition(.asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            ))

            Divider()

            footer
        }
        .tint(Color.brandAccent)
        .frame(width: WelcomeRootView.windowSize.width, height: WelcomeRootView.windowSize.height)
        .onAppear { viewModel.refreshStatuses() }
        .onReceive(pollTimer) { _ in viewModel.refreshStatuses() }
    }

    // MARK: Navigation chrome

    private var progressDots: some View {
        HStack(spacing: 8) {
            ForEach(WizardStep.allCases, id: \.self) { s in
                Capsule()
                    .fill(s == step ? Color.brandAccent : Color.secondary.opacity(0.25))
                    .frame(width: s == step ? 22 : 7, height: 7)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: step)
    }

    private var footer: some View {
        HStack {
            if step != .welcome {
                Button(t("Back")) { goBack() }
            }
            Spacer()
            Button(step == .done ? t("Get Started") : t("Continue")) { advance() }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
        }
        .padding(16)
    }

    /// Persists whatever the step being left owns, so it lands even for someone who never
    /// reaches the final "Get Started" (`complete()` persists everything again anyway as a
    /// safety net, but this makes leaving a step feel committed immediately, matching the
    /// commit-semantics rule at the top of this file).
    private func persistLeaving(_ leavingStep: WizardStep) {
        switch leavingStep {
        case .welcome: viewModel.persistUserName()
        case .vocabulary: viewModel.persistVocabulary()
        case .permAccessibility, .permMic, .speechModel, .done: break
        }
    }

    private func advance() {
        persistLeaving(step)
        guard let next = WizardStep(rawValue: step.rawValue + 1) else {
            viewModel.complete()
            return
        }
        withAnimation { step = next }
    }

    private func goBack() {
        guard let previous = WizardStep(rawValue: step.rawValue - 1) else { return }
        withAnimation { step = previous }
    }

    // MARK: Steps

    private var welcomeStep: some View {
        stepScaffold(
            title: t("Welcome to Better Voice"),
            subtitle: t("Dictate into any app with a hotkey, and turn meeting recordings into speaker-labelled transcripts you can copy or save — everything runs locally on your Mac.")
        ) {
            BrandWaveform(height: 56)
        } content: {
            nameField
                .frame(maxWidth: 320)
        }
    }

    /// Labels the user's own voice in transcripts — falls back to "You" if left
    /// blank. Prefilled from the Mac account name (`NSFullUserName()`) so most people never
    /// have to type anything here.
    private var nameField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t("Your name")).font(.caption).foregroundStyle(.secondary)
            TextField(t("Your name"), text: $viewModel.userName)
                .textFieldStyle(.roundedBorder)
                .onSubmit { viewModel.persistUserName() }
        }
    }

    // MARK: Permission steps — one per screen, granted in sequence, auto-advancing on grant

    /// Dictation permission 1 of 2: Accessibility. It powers BOTH capabilities — the global hotkey
    /// (an active `CGEventTap`, which macOS gates on Accessibility, NOT Input Monitoring) and typing
    /// the transcribed text at the cursor (the AX API). One grant, both capabilities — which is why
    /// there is no separate "Input Monitoring" step: an active keyboard tap never uses that service
    /// (that's why its pane read "No Items"), and the app does no listen-only input work at all.
    private var permAccessibilityStep: some View {
        stepScaffold(
            title: t("Dictate Anywhere"),
            subtitle: t("Tap your hotkey and speak, then tap again — or just hold it while you talk. Better Voice types the text at your cursor in any app. Both the hotkey and typing use a single macOS permission: Accessibility.")
        ) {
            stepIcon("keyboard")
        } content: {
            VStack(spacing: 16) {
                hotkeyChip
                permissionGate(
                    kind: .accessibility,
                    granted: viewModel.permissions.accessibility,
                    grant: { viewModel.grantAccessibility() },
                    settingsHint: t("If System Settings opens, switch on Better Voice under Accessibility, then come back — this screen advances on its own.")
                )
            }
            .frame(maxWidth: 460)
        }
        .onChange(of: viewModel.permissions.accessibility) { _, granted in
            if granted { autoAdvance(from: .permAccessibility) }
        }
    }

    /// Dictation permission 2 of 2: Microphone (recorded only while the hotkey is held, transcribed on-device).
    private var permMicStep: some View {
        stepScaffold(
            title: t("Hear Your Voice"),
            subtitle: t("Better Voice records your microphone only while you're dictating or recording a meeting, and transcribes it on-device.")
        ) {
            stepIcon("mic")
        } content: {
            permissionGate(
                kind: .microphone,
                granted: viewModel.permissions.microphone,
                grant: { viewModel.grantMicrophone() },
                settingsHint: t("If you previously declined, switch on Better Voice under Microphone in System Settings.")
            )
            .frame(maxWidth: 460)
        }
        .onChange(of: viewModel.permissions.microphone) { _, granted in
            if granted { autoAdvance(from: .permMic) }
        }
    }

    private var hotkeyChip: some View {
        HStack(spacing: 10) {
            Image(systemName: "command")
                .foregroundStyle(.secondary)
            Text(viewModel.hotkeyDisplayName)
                .font(.system(.body, design: .monospaced))
            Spacer()
            Button(t("Change...")) { WindowRouter.shared.open(id: WindowID.hotkey) }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    /// Optional at onboarding — skippable, so `complete()` / "Get Started" is never gated on it.
    private var vocabularyStep: some View {
        stepScaffold(
            title: t("Vocabulary"),
            subtitle: t("Add words Better Voice should get right — industry terms, product and brand names, acronyms, names it might mis-hear.")
        ) {
            stepIcon("textformat.abc")
        } content: {
            VStack(alignment: .leading, spacing: 8) {
                freeformEditor(
                    text: $viewModel.vocabularyText,
                    placeholder: t("One term per line, e.g.\nFluidAudio\nAcme Corp\nKubernetes")
                )
                Text(t("Optional — skip and add this anytime in Settings."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: 460)
        }
    }

    /// Multi-line text editor for the Vocabulary step — a plain `TextEditor` with a lightweight
    /// placeholder overlay, since SwiftUI has no built-in one.
    private func freeformEditor(text: Binding<String>, placeholder: String) -> some View {
        ZStack(alignment: .topLeading) {
            if text.wrappedValue.isEmpty {
                Text(placeholder)
                    .font(.callout)
                    .foregroundStyle(.secondary.opacity(0.6))
                    .padding(.horizontal, 13)
                    .padding(.vertical, 16)
                    .allowsHitTesting(false)
            }
            TextEditor(text: text)
                .font(.callout)
                .scrollContentBackground(.hidden)
                .padding(8)
        }
        .frame(height: 160)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.15)))
    }

    /// The speech model: a one-time ~570 MB download that dictation can't work without. It starts
    /// at launch anyway; this step makes it visible (and retryable) instead of a silent wait behind
    /// the first hotkey press. Continue is never blocked — the download carries on in the background.
    private var speechModelStep: some View {
        stepScaffold(
            title: t("Speech Model"),
            subtitle: t("Better Voice turns speech into text on your Mac with Cohere Transcribe 2. It downloads once, about 570 MB, and you can keep going while it does.")
        ) {
            stepIcon("waveform")
        } content: {
            VStack(spacing: 12) {
                switch viewModel.asrPhase {
                case .installed:
                    Label(t("Speech model ready"), systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                case .downloading(let fraction):
                    ProgressView(value: fraction)
                        .frame(maxWidth: 360)
                    Text(viewModel.asrActivity ?? t("Downloading speech model…"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                case .notInstalled:
                    Button(t("Download Now")) { viewModel.prepareSpeechModel() }
                        .buttonStyle(.borderedProminent)
                case .failed:
                    Text(t("The download didn't finish. Check your connection and try again."))
                        .font(.callout)
                        .foregroundStyle(.orange)
                    Button(t("Retry")) { viewModel.prepareSpeechModel() }
                }
                if let warning = viewModel.lowDiskWarning, viewModel.asrPhase != .installed {
                    Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
            }
            .frame(maxWidth: 460)
        }
    }

    private var doneStep: some View {
        stepScaffold(
            title: t("You're all set"),
            subtitle: t("Here's what you can do next. Revisit permissions and setup anytime from Settings.")
        ) {
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 44, weight: .medium))
                .foregroundStyle(.green)
                .frame(height: 52)
        } content: {
            VStack(spacing: 22) {
                doneRecap
                    .frame(maxWidth: 520)
                tryItField
                    .frame(maxWidth: 420)
            }
        }
    }

    /// A place to try dictation before leaving onboarding: click in, use the hotkey, see the text.
    @State private var tryItText = ""
    private var tryItField: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(t("Try it: click below, then press \(viewModel.hotkeyDisplayName) and say something."))
                .font(.caption)
                .foregroundStyle(.secondary)
            TextField(t("Your words appear here"), text: $tryItText, axis: .vertical)
                .lineLimit(2...3)
                .textFieldStyle(.roundedBorder)
        }
    }

    /// Three equal (33/33/33) columns — icon + title + one line — recapping the app's three
    /// entry points, using the ACTUAL configured hotkeys (not hardcoded defaults) so a user who
    /// changed either binding earlier in the wizard sees what they'll really need to press.
    /// `ViewThatFits` falls back to a stacked column layout if the window is ever narrower than
    /// three columns comfortably fit (the window itself is fixed-size today, but this keeps the
    /// recap correct if that ever changes).
    private var doneRecap: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: 20) {
                recapColumn(icon: "keyboard", title: t("Dictate"), detail: dictateRecapDetail)
                recapColumn(icon: "square.and.arrow.down", title: t("Import a recording"), detail: importRecapDetail)
                recapColumn(icon: "record.circle", title: t("Record a meeting"), detail: recordRecapDetail)
            }
            VStack(alignment: .leading, spacing: 20) {
                recapColumn(icon: "keyboard", title: t("Dictate"), detail: dictateRecapDetail)
                recapColumn(icon: "square.and.arrow.down", title: t("Import a recording"), detail: importRecapDetail)
                recapColumn(icon: "record.circle", title: t("Record a meeting"), detail: recordRecapDetail)
            }
        }
    }

    private var dictateRecapDetail: String {
        t("Tap \(viewModel.hotkeyDisplayName) to type text wherever your cursor is.")
    }

    private var importRecapDetail: String {
        t("Drop in a recording to get a transcript you can copy or save.")
    }

    private var recordRecapDetail: String {
        t("Tap \(viewModel.meetingHotkeyDisplayName) — or Start Meeting in the menu bar — to capture a call.")
    }

    private func recapColumn(icon: String, title: String, detail: String) -> some View {
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(.system(size: 26, weight: .medium))
                .foregroundStyle(Color.brandAccent)
                .frame(height: 30)
            Text(title)
                .font(.subheadline).bold()
                .multilineTextAlignment(.center)
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Helpers

    /// One-permission-per-screen control: a prominent Grant button that fires the system prompt
    /// (or deep-links to Settings via the secondary button when macOS won't re-prompt), or a
    /// ✓ once granted. The wizard auto-advances on the grant (each step's `.onChange`), so there's
    /// no separate confirm step.
    @ViewBuilder
    private func permissionGate(
        kind: PermissionKind,
        granted: Bool,
        grant: @escaping () -> Void,
        settingsHint: String
    ) -> some View {
        if granted {
            Label(t("Granted"), systemImage: "checkmark.circle.fill")
                .font(.title3)
                .foregroundStyle(.green)
                .padding(.vertical, 10)
        } else {
            VStack(spacing: 10) {
                Button(action: grant) {
                    Text(t("Grant Access")).frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)

                Button(t("Open System Settings")) { viewModel.openSettings(for: kind) }
                    .buttonStyle(.link)
                    .font(.callout)

                Text(settingsHint)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// Advance off a permission step shortly after its grant lands, so the ✓ is visible first.
    /// Guarded on `step` so a manual Back/Continue in the delay window isn't overridden.
    private func autoAdvance(from expected: WizardStep) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(650))
            if step == expected { advance() }
        }
    }

    /// Shared layout for every step: a large SF Symbol (or brand mark) visual, a title, a short
    /// "why this matters" subtitle, then the step's own controls.
    @ViewBuilder
    private func stepScaffold<Icon: View, Content: View>(
        title: String,
        subtitle: String,
        @ViewBuilder icon: () -> Icon,
        @ViewBuilder content: () -> Content
    ) -> some View {
        VStack(spacing: 18) {
            Spacer(minLength: 0)
            icon()
            VStack(spacing: 8) {
                Text(title)
                    .font(.title).bold()
                    .multilineTextAlignment(.center)
                Text(subtitle)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: 440)
            }
            content()
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stepIcon(_ symbolName: String) -> some View {
        Image(systemName: symbolName)
            .font(.system(size: 40, weight: .medium))
            .foregroundStyle(Color.brandAccent)
            .frame(height: 52)
            .accessibilityHidden(true)   // decorative; the step title says what it is
    }
}
