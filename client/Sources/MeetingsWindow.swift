import SwiftUI
import UserNotifications

/// Owns the one meeting the app works on at a time, independent of any window.
///
/// The session lives here rather than as the main window's `@State`, so closing the window never
/// throws away work: processing simply carries on in the background, and reopening the window
/// shows it exactly where it was. When a backgrounded recording finishes (or fails),
/// `MeetingHost` posts a notification; the menu bar shows its progress meanwhile.
///
/// When the session finishes (`MeetingSession.finish()` — Done / Close), the host replaces it with
/// a fresh one at the file-choosing screen.
@MainActor
@Observable
final class MeetingHost {
    static let shared = MeetingHost()

    private(set) var session: MeetingSession

    /// Whether the main window is on screen. Notifications are for a user who isn't looking.
    var isWindowVisible = false

    private init() {
        session = MeetingSession()
        wire(session)
    }

    /// True while it's safe to throw away the current session: nothing has been processed yet, or
    /// it reached a terminal screen. Processing in flight must never be silently replaced. A
    /// finished transcript can be: it's on disk already, and `prepareToClose` settles the rest.
    var canReplaceSession: Bool {
        switch session.step {
        case .setup, .result, .failed:
            return true
        case .processing:
            return false
        }
    }

    /// True while a recording is being processed, for the menu-bar glyph.
    var isProcessing: Bool { session.step == .processing }

    /// Short status for the menu bar while a recording is processing or a transcript is waiting
    /// unseen; nil when there's nothing to say.
    var menuStatus: String? {
        switch session.step {
        case .processing:
            if session.phase == .transcribing {
                return t("Transcribing meeting… \(Int(session.progress * 100))%")
            }
            return session.phase.label
        case .result:
            return isWindowVisible ? nil : t("Transcript ready — click to open")
        case .setup, .failed:
            return nil
        }
    }

    /// Enters a fresh import (drag-and-drop), single-flight via `canReplaceSession`.
    func startImport(_ fileURL: URL?) {
        guard canReplaceSession else { return }
        resetSession(fileURL: fileURL)
    }

    /// Take-and-act on whatever `ImportLauncher` has pending. Guarded by `canReplaceSession`
    /// BEFORE consuming, so a request arriving mid-processing (unsafe to replace) is left pending —
    /// picked up when the current one finishes rather than silently dropped.
    func drainPendingRequest() {
        guard canReplaceSession, let request = ImportLauncher.shared.consume() else { return }
        switch request {
        case .importFile(let fileURL):
            resetSession(fileURL: fileURL)
        case .liveMeeting(let micFileURL, let systemFileURL):
            let fresh = replaceSession()
            fresh.beginLiveMeeting(micFileURL: micFileURL, systemFileURL: systemFileURL)
        }
    }

    // MARK: - Private

    /// When a session finishes, reset to a fresh one AND re-drain: a request that arrived while it
    /// was mid-flight is now safe to act on.
    private func onSessionFinished() {
        resetSession(fileURL: nil)
        drainPendingRequest()
    }

    private func resetSession(fileURL: URL?) {
        replaceSession().fileURL = fileURL
    }

    /// Settle the outgoing session (voice profiles learned, transcript copy flushed), then install
    /// a fresh one.
    @discardableResult
    private func replaceSession() -> MeetingSession {
        session.prepareToClose()
        let fresh = MeetingSession()
        wire(fresh)
        session = fresh
        return fresh
    }

    private func wire(_ session: MeetingSession) {
        session.onFinish = { [weak self] in self?.onSessionFinished() }
        session.onStepChange = { [weak self] session, step in self?.stepChanged(session, step) }
    }

    /// Tell a user who isn't looking that their transcript is ready, or that it failed.
    private func stepChanged(_ changed: MeetingSession, _ step: MeetingStep) {
        guard !(isWindowVisible && NSApp.isActive) else { return }
        switch step {
        case .result:
            MeetingNotifications.post(t("Transcript ready"), changed.title)
        case .failed(let message):
            MeetingNotifications.post(t("Transcription failed"), message)
        case .setup, .processing:
            break
        }
    }
}

/// Local notifications for backgrounded processing. Clicking one opens the main window, which shows
/// the session where it is (the result, usually). Permission is requested the first time one is
/// needed; if it's declined the menu bar status is still there.
@MainActor
enum MeetingNotifications {
    private static let delegate = Delegate()

    /// Call at launch, so clicking a notification from an earlier run still opens the window.
    static func installDelegate() {
        UNUserNotificationCenter.current().delegate = delegate
    }

    static func post(_ title: String, _ body: String) {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        Task {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else {
                Logger.log("Meeting", "Notification not shown (not authorized): \(title)")
                return
            }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: "meeting", content: content, trigger: nil))
        }
    }

    private final class Delegate: NSObject, UNUserNotificationCenterDelegate {
        func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
            await MainActor.run { WindowRouter.shared.open(id: WindowID.main) }
        }

        func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
            [.banner, .sound]
        }
    }
}

/// Main-window root: hosts the current session's screen. There is no in-app library — a finished
/// transcript is shown once, with Copy and Save, and kept in the Transcripts folder.
struct MeetingsRootView: View {
    private let host = MeetingHost.shared

    var body: some View {
        MeetingView(session: host.session)
            .frame(minWidth: 720, minHeight: 480)
            // File-menu commands (⌘N / ⌘O) request an import via ImportLauncher; drag-in drops a
            // file straight onto the window. Both replace the current session — guarded so
            // processing in flight is never silently discarded.
            .dropDestination(for: URL.self) { urls, _ in
                guard let url = urls.first, host.canReplaceSession else { return false }
                host.startImport(url)
                return true
            }
            // Drain any pending ImportLauncher request from BOTH change and appear: `openWindow`
            // doesn't synchronously mount this view, so a request enqueued while the window was
            // closed bumps the token before this `.onChange` subscriber exists — `.onAppear` on
            // the freshly-mounted view is what catches it. `consume()` is read-and-clear, so both
            // firing for one request can't double-import (see ImportLauncher).
            .onChange(of: ImportLauncher.shared.requestToken) { host.drainPendingRequest() }
            .onAppear {
                host.isWindowVisible = true
                host.drainPendingRequest()
            }
            .onDisappear { host.isWindowVisible = false }
    }
}
