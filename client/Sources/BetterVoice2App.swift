import AppKit
import SwiftUI
import UniformTypeIdentifiers
import BetterVoiceCore

/// Entry point. Not the SwiftUI `App` itself, so a debug-only bench harness can take over the process
/// before any scene machinery spins up; the GUI path hands off to `BetterVoice2App.main()` (SwiftUI's
/// synthesized entry). Bench dispatch lives in `Sources/Bench/`, which is not compiled at all in
/// release — see `BenchEntry`.
@main
enum BetterVoice2Main {
    static func main() {
        #if BENCH
        if BenchEntry.runIfRequested() { return }
        #endif

        BetterVoice2App.main()
    }
}

/// SwiftUI app: `MenuBarExtra` replaces the old NSStatusItem, and windows are `Window` scenes —
/// the meeting window (main), onboarding, hotkeys, the vocabulary editor, and Settings.
struct BetterVoice2App: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        MenuBarExtra {
            MenuBarMenu(
                model: appDelegate.menuModel,
                meetingCoordinator: appDelegate.meetingCoordinator,
                permissions: appDelegate.permissionStore
            )
        } label: {
            MenuBarLabel(model: appDelegate.menuModel, meetingCoordinator: appDelegate.meetingCoordinator)
        }

        // The main Dock window: choose a file, watch it process, read and copy/save the transcript.
        // There's no in-app library to browse — each transcript is also kept in the Transcripts
        // folder. Launch is controlled explicitly by AppDelegate (gated on onboarding), so suppress
        // the default auto-open + restoration like the other windows.
        Window(t("Better Voice"), id: WindowID.main) {
            MeetingsRootView()
        }
        .defaultSize(width: 960, height: 600)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)
        // File-menu commands drive the main window via ImportLauncher: open (or focus) the main
        // window, then bump the launcher token that MeetingsRootView observes.
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(t("New Import…")) {
                    WindowRouter.shared.open(id: WindowID.main)
                    ImportLauncher.shared.requestNew(file: nil)
                }
                .keyboardShortcut("n")

                Button(t("Open Audio File…")) {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.audio]
                    panel.canChooseFiles = true
                    panel.canChooseDirectories = false
                    panel.allowsMultipleSelection = false
                    if panel.runModal() == .OK, let url = panel.url {
                        WindowRouter.shared.open(id: WindowID.main)
                        ImportLauncher.shared.requestNew(file: url)
                    }
                }
                .keyboardShortcut("o")
            }
        }

        // First-launch onboarding. Opened explicitly by AppDelegate when onboarding_version is
        // stale, and from the menu anytime.
        Window(t("Welcome to Better Voice"), id: WindowID.welcome) {
            WelcomeRootView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        // Window scenes auto-open at launch by default — wrong for a menu-bar-driven app, hence
        // suppressed launch + disabled restoration.
        Window(t("Better Voice Set Hotkey"), id: WindowID.hotkey) {
            HotKeyRootView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        // Vocabulary editor. Opened on demand from Settings via WindowRouter; suppressed +
        // non-restoring like the rest.
        Window(t("Vocabulary"), id: WindowID.vocabulary) {
            VocabularyRootView()
        }
        .windowResizability(.contentSize)
        .defaultLaunchBehavior(.suppressed)
        .restorationBehavior(.disabled)

        // Standard macOS Settings scene (⌘, via the menu's SettingsLink).
        Settings {
            SettingsRootView()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    /// The live delegate, for entry points outside the scene graph (App Intents, URL scheme).
    /// SwiftUI's `NSApp.delegate` is its own adaptor, not this object.
    private(set) static weak var shared: AppDelegate?

    override init() {
        super.init()
        AppDelegate.shared = self
    }

    // Constructed at delegate init (before the scene body evaluates) so the App struct can
    // hand them to the MenuBarExtra views.
    let voiceModule = VoiceModule()
    let menuModel = MenuBarModel()
    let meetingCoordinator = MeetingCoordinator()
    /// Single source of truth for live permission state — drives both the menu bar and onboarding.
    let permissionStore = PermissionStore.shared

    private let config = RuntimeConfig.shared
    private let recordingIndicator = RecordingIndicator.shared
    private var updater: UpdaterController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        // A regular Dock app with a menu-bar item.
        NSApp.setActivationPolicy(.regular)

        // The support directory is fixed (no user choice, no onboarding step) — just make sure
        // it exists before anything (SpeakerStore, Vocabulary, MeetingHistory)
        // does its first file I/O.
        SupportDir.ensureExists()

        // Whether first-launch onboarding runs this session (gates the window opened at the end).
        let needsOnboarding = config.onboardingVersion < WelcomeViewModel.currentOnboardingVersion

        // Launch (almost) never prompts for permissions — the shared PermissionStore QUERIED fresh
        // at its init. The old code fired the Accessibility + Input Monitoring + Microphone system
        // dialogs back-to-back for a returning user (three prompts + Settings panes stacked on
        // launch), and pre-consumed Input Monitoring's one-shot dialog so onboarding's "Grant" fell
        // through to an empty ("No Items") pane. Now permissions are granted either in onboarding
        // (sequentially, one prompt at a time) or just-in-time at the point of use — dictation
        // requests the mic (VoiceModule), meetings ask for System Audio — while the menu bar shows
        // a live ⚠ for anything missing.
        Logger.log("App", "Permissions at launch — accessibility: \(permissionStore.accessibility), microphone: \(permissionStore.microphone)")

        // The ONE launch prompt kept, for returning users only: Accessibility. It's the sole
        // permission with no just-in-time path — without it the hotkey tap can't even be created,
        // so nothing at the point of use is alive to ask, and a since-revoked grant (TCC reset,
        // macOS upgrade, re-signed build) would otherwise dead-end silently until the user happens
        // to open the menu and notice the ⚠ row. A single dialog; none of the old triple-stack.
        if !needsOnboarding, !permissionStore.accessibility {
            _ = PermissionManager.checkAccessibility()
        }

        // Warm the speech model and mirror its phase into the dictation gate and the menu bar.
        startSpeechEngineWatch()

        #if BENCH
        // Dev-only: BV_AUTODICTATE=<seconds> starts a dictation 4 s after launch and stops it that
        // many seconds later (pair with BV_FAKE_MIC to replay a recording). Never set in normal use.
        if let seconds = ProcessInfo.processInfo.environment["BV_AUTODICTATE"].flatMap(Double.init) {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(4))
                self?.voiceModule.toggle()
                try? await Task.sleep(for: .seconds(seconds))
                self?.voiceModule.toggle()
            }
        }
        #endif

        // wire up the voice module
        voiceModule.onStateChange = { [weak self] state in
            guard let self else { return }
            self.menuModel.isRecording = (state == .recording)
            self.menuModel.isProcessing = (state == .transcribing)
            // Esc means "cancel" only while there is a dictation to cancel.
            GlobalHotKey.shared.cancelArmed = (state != .idle)
            switch state {
            case .recording:
                self.recordingIndicator.setTranscribing(false)
                self.recordingIndicator.show(owner: .dictation)
                DictationSound.playStart()
            case .transcribing:
                // First non-recording state after a real recording — play the stop cue here (not on
                // .idle) so it fires exactly once.
                //
                // The HUD deliberately STAYS UP (decision 4). It used to be hidden here, which was
                // fine while transcription finished as the hotkey was released; batch transcription
                // puts a real gap here, and an empty screen across it is indistinguishable from the
                // dictation having been silently dropped.
                self.recordingIndicator.setTranscribing(true)
                DictationSound.playStop()
            case .idle:
                self.recordingIndicator.setTranscribing(false)
                self.recordingIndicator.hide(owner: .dictation)
            }
        }
        voiceModule.onAudioLevel = { [weak self] level in
            self?.recordingIndicator.update(level: level)
        }
        voiceModule.onPreviewText = { [weak self] committed, provisional in
            self?.recordingIndicator.setPreview(committed: committed, provisional: provisional)
        }
        // A press that arrives before the models are down has to say something. A refused hotkey with
        // no feedback is indistinguishable from a dead one — and the notch HUD is a 38pt waveform
        // wing with nowhere to put a sentence, so this goes through the notification channel the app
        // already reserves for real faults.
        voiceModule.onModelsUnavailable = { _ in
            // No percentage, and a duration instead: the fetch is ~470 MB and the only number the
            // library offers is not summable across its four files, so "a few minutes" is both more
            // honest and more useful than a bar that sits at 0% for most of the wait.
            Notify.warn(
                t("Dictation not ready yet"),
                t("Better Voice is downloading its speech model (about 470 MB, usually a few minutes). Dictation works as soon as it finishes — progress is in the menu bar.")
            )
        }

        // register the global hotkey
        // Physical edges only; VoiceModule decides tap-to-toggle vs hold-to-talk (and ignores
        // presses while a transcription is in flight).
        GlobalHotKey.shared.onDictationDown = { [weak self] in
            self?.voiceModule.onHotKeyDown()
        }
        GlobalHotKey.shared.onDictationUp = { [weak self] in
            self?.voiceModule.onHotKeyUp()
        }
        GlobalHotKey.shared.onDictationOtherKey = { [weak self] in
            self?.voiceModule.onHotKeyOtherKey()
        }
        GlobalHotKey.shared.onCancelKey = { [weak self] in
            self?.voiceModule.cancel()
        }
        GlobalHotKey.shared.onDictationReset = { [weak self] in
            self?.voiceModule.resetHotKeyGesture()
        }
        voiceModule.onCancel = { [weak self] in
            DictationSound.playCancel()
            self?.recordingIndicator.announce(t("Dictation cancelled"))
        }
        // Meeting hotkey: a fire-once toggle (no processing gate needed — toggleMeeting() is
        // already start/stop-gated by MeetingCoordinator's own state machine, same guard the menu
        // bar's Start/Stop row relies on).
        GlobalHotKey.shared.onMeetingFire = { [weak self] in
            self?.meetingCoordinator.toggleMeeting()
        }
        GlobalHotKey.shared.start()
        MeetingNotifications.installDelegate()

        // Keep the shared permission store live and self-heal the hotkey tap: when the app
        // reactivates (e.g. the user just granted Accessibility in System Settings), re-query
        // and, if Accessibility is now granted but the tap isn't live, recreate it — no relaunch
        // needed. This activation refresh also keeps the menu bar's permission rows current, though
        // the menu's own `.onAppear` refresh is the primary path there (a status-item click does
        // not activate the app, so this observer alone would miss it).
        NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.syncPermissions() }
        }

        // Start the Sparkle updater (scheduled checks per Info.plist SUEnableAutomaticChecks); the
        // menu re-renders to show "Update to X…" when one is found. Without this the bundled
        // framework + feed URL do nothing — no checks, no menu item (the gap that made 1.0/1.0.1
        // never actually self-update). Skipped on dev builds, which strip the feed URL.
        if UpdaterController.isEnabled {
            let updater = UpdaterController.shared
            updater.onUpdateStateChange = { [weak self] in
                self?.menuModel.availableUpdateVersion = UpdaterController.shared.availableUpdateVersion
            }
            self.updater = updater
        }

        Logger.log("App", "App launched")

        // Gate the main window on onboarding: show Welcome (and NOT the main window) when
        // onboarding_version is stale relative to the current onboarding. Otherwise open the
        // main window directly. (The support dir is always ready, so there's no "not configured
        // yet" case to check anymore.)
        if needsOnboarding {
            Logger.log("App", "Onboarding required — opening Welcome")
            WindowRouter.shared.openWelcome()
        } else {
            WindowRouter.shared.open(id: WindowID.main)
        }
    }

    /// Re-query permissions into the shared store and heal the hotkey tap when Accessibility is
    /// granted but the tap isn't live (it was granted in System Settings after launch, so the
    /// launch-time `GlobalHotKey.start()` couldn't create it). Called on every app reactivation.
    private func syncPermissions() {
        permissionStore.refresh()
        GlobalHotKey.shared.restartIfNeeded(accessibilityGranted: permissionStore.accessibility)
    }

    /// Reopen (Dock click / relaunch) with no visible windows: open the main window — the
    /// support dir is always ready, so there's no onboarding gate to resume here.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        WindowRouter.shared.open(id: WindowID.main)
        return true
    }

    // MARK: - Speech engine warm-up + phase watch

    private var speechEngineWatch: Task<Void, Never>?

    /// Warm the selected engine and watch its model phase. Called at launch and again on every
    /// engine switch (`SpeechEngines.onSelectionChange`), replacing the previous watch.
    ///
    /// **Warm-up.** So the first hotkey press or import never pays for loading models. Measured on
    /// the 57-minute fixture with Parakeet: 174.4s cold against 42.4s warm, so the cold path is
    /// ~132s of first-run download plus CoreML compile — far too long to sit behind a hotkey.
    /// Fire-and-forget, and deliberately NOT gated on `needsOnboarding`: a returning user whose
    /// cache was cleared needs it just as much, and `prepare` is idempotent and single-flighted, so
    /// racing onboarding's own download yields one fetch rather than two. Failures are logged and
    /// swallowed — the import path re-prepares and reports a real error there, where a user is
    /// actually watching.
    ///
    /// **Watch.** Mirrors the phase into the two places that need it: the dictation gate (so the
    /// hotkey can refuse a press instead of recording audio it cannot transcribe) and the menu bar
    /// (so a first-run download is something the user can SEE). Polling rather than a stream:
    /// `AsrModelStore` is deliberately Foundation-only and publishes no observation seam, and a
    /// half-second tick against an in-process actor costs nothing next to the download it is
    /// reporting on. It stops as soon as the models are installed.
    private func startSpeechEngineWatch() {
        speechEngineWatch?.cancel()
        let engine = SpeechEngines.current

        Task {
            do {
                try await engine.prepare()
                Logger.log("App", "ASR models warm (\(engine.engineID))")
            } catch {
                Logger.log("App", "ASR warm-up failed (will retry at point of use): \(error)")
            }
        }

        speechEngineWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let phase = await engine.phase
                guard let self, !Task.isCancelled else { return }
                self.voiceModule.applyModelPhase(phase)
                self.menuModel.asrPhase = phase
                // Stage text ("file 2 of 4") rather than a percentage. The downloader logs each
                // transition itself, so this loop only mirrors it to the UI — 1.1.0 wrote NOTHING on
                // this path across a 470 MB fetch, which is why the hang was indistinguishable from a
                // broken hotkey in the log.
                self.menuModel.asrActivity = engine.activity
                if case .installed = phase { break }
                try? await Task.sleep(for: .milliseconds(500))
            }
        }
    }

    /// Guards ⌘Q / the menu-bar Quit against silently destroying in-flight work: a meeting
    /// recording in progress, and a recording still being processed. Closing the window is
    /// harmless (processing carries on in the background); quitting is not. A finished transcript
    /// needs no guard: it is already in the Transcripts folder.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        // A meeting recording in progress happens BEFORE any session exists (the WAVs aren't
        // handed off until Stop), so `MeetingHost`'s session below never sees it; this is its
        // own guard.
        if meetingCoordinator.isActive, !confirmQuitDuringMeetingRecording() {
            return .terminateCancel
        }
        return confirmQuitDuringProcessing(MeetingHost.shared.session) ? .terminateNow : .terminateCancel
    }

    func applicationWillTerminate(_ notification: Notification) {
        // Quitting mid-recording is already confirmed by this point (applicationShouldTerminate)
        // — tear down any live Core Audio tap/aggregate device so it doesn't leak past exit.
        meetingCoordinator.forceStopForQuit()
        // Settle a finished transcript: write any name edits still waiting on the debounce.
        MeetingHost.shared.session.prepareToClose()
        GlobalHotKey.shared.stop()
        Logger.log("App", "App terminated")
    }
}
