import AppKit
import SwiftUI
import UserNotifications
import BetterVoiceCore

/// The "Still recording?" question, as a small floating card that never takes keyboard focus.
///
/// He is most likely in a browser or a notes app when a call ends. A `.nonactivatingPanel` that
/// refuses key/main status can be clicked without Better Voice becoming the active app, so a
/// half-typed sentence in the other app keeps its caret and nothing the user types lands on a
/// button. It has no default button and no key equivalents for the same reason: Return must keep
/// meaning "new line" in the app he is typing in.
///
/// Styled to match the recording HUD's live-transcript bubble (solid brand purple, white text,
/// rounded) and placed just under the menu bar where the HUD hangs.
@MainActor
final class MeetingSilencePrompt {

    private var panel: NSPanel?
    private var activationObserver: NSObjectProtocol?

    var isShowing: Bool { panel != nil }

    private static let size = NSSize(width: 392, height: 128)

    /// Show the card (or refresh its wording if already up). `onStop` / `onKeep` fire once, after
    /// which the card is gone.
    func show(silentFor: TimeInterval, onStop: @escaping () -> Void, onKeep: @escaping () -> Void) {
        let message = Self.message(silentFor: silentFor)
        hide()

        let size = Self.size
        let screen = NSScreen.main ?? NSScreen.screens.first!
        let frame = NSRect(
            x: screen.frame.midX - size.width / 2,
            y: screen.visibleFrame.maxY - size.height - 14,
            width: size.width,
            height: size.height
        )
        let panel = PromptPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver                  // same level as the recording HUD: also above full-screen call windows
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false                      // the card draws its own
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        // Visible on every Space and over full-screen apps (a meeting is often full-screen).
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        panel.isMovableByWindowBackground = true

        let root = MeetingSilencePromptView(
            message: message,
            onStop: { [weak self] in self?.hide(); onStop() },
            onKeep: { [weak self] in self?.hide(); onKeep() }
        )
        let host = FirstClickHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host

        panel.alphaValue = 0
        panel.orderFrontRegardless()                 // front WITHOUT activating the app or taking key
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 1
        }
        self.panel = panel

        // Clicking the notification activates the app (and opens its window); make sure the card is
        // on top of whatever just came forward.
        activationObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.panel?.orderFrontRegardless() }
        }

        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue]
        )
        Logger.log("UI", "Silence prompt shown at \(frame)")
    }

    func hide() {
        if let activationObserver { NotificationCenter.default.removeObserver(activationObserver) }
        activationObserver = nil
        guard let panel else { return }
        self.panel = nil
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        Logger.log("UI", "Silence prompt hidden")
    }

    /// "No one has spoken for 30 seconds." — the duration is the one the monitor actually waited.
    static func message(silentFor seconds: TimeInterval) -> String {
        t("No one has spoken for \(durationText(seconds)).")
    }

    /// "30 seconds", "2 minutes" — localized by the system rather than by hand-built plurals.
    static func durationText(_ seconds: TimeInterval) -> String {
        let formatter = DateComponentsFormatter()
        formatter.unitsStyle = .full
        formatter.allowedUnits = seconds >= 60 && seconds.truncatingRemainder(dividingBy: 60) == 0 ? [.minute] : [.second]
        formatter.maximumUnitCount = 1
        return formatter.string(from: seconds) ?? "\(Int(seconds)) s"
    }
}

/// The panel is never key, so its content view is never in an "active window" when clicked; without
/// this the first click on a button would be swallowed as an activation click.
private final class FirstClickHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Never key, never main: clicks reach the buttons, keystrokes stay with the app he is typing in.
private final class PromptPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

private struct MeetingSilencePromptView: View {
    let message: String
    let onStop: () -> Void
    let onKeep: () -> Void

    // Same brand purple as the HUD's live-transcript bubble (#5847d6; white on it is 6.4:1).
    private static let purple = Color(nsColor: NSColor(srgbRed: 0x58 / 255, green: 0x47 / 255, blue: 0xd6 / 255, alpha: 0.96))

    var body: some View {
        VStack(spacing: 12) {
            VStack(spacing: 2) {
                Text(t("Still recording?"))
                    .font(.system(size: 14, weight: .semibold))
                Text(message)
                    .font(.system(size: 13, weight: .regular))
                    .opacity(0.92)
            }
            .multilineTextAlignment(.center)
            .foregroundStyle(.white)

            HStack(spacing: 10) {
                Button(action: onKeep) {
                    Text(t("Keep Recording"))
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(.white.opacity(0.18)))
                        .overlay(Capsule().strokeBorder(.white.opacity(0.45), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t("Keep Recording"))

                Button(action: onStop) {
                    Text(t("Stop Recording"))
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Self.purple)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(.white))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t("Stop Recording"))
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            RoundedRectangle(cornerRadius: 18)
                .fill(Self.purple)
                .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
        )
        .padding(6)   // room for the shadow inside the panel
    }
}

/// The same question as a user notification, for when he has walked away from the screen.
///
/// Clicking it does NOT stop anything: the app's notification delegate (`ImportNotifications`,
/// installed at launch) opens the main window, and `MeetingSilencePrompt` re-raises itself when the
/// app activates. Stopping is only ever done from the card's own button.
@MainActor
enum MeetingSilenceNotification {
    private static let identifier = "meeting-silence"
    /// Bumped by `clear()`: a `post` still waiting on the first-run permission dialog must not
    /// deliver a notification for a question that has been answered since.
    private static var generation = 0

    static func post(silentFor seconds: TimeInterval) {
        generation += 1
        let mine = generation
        let center = UNUserNotificationCenter.current()
        let title = t("Still recording?")
        let body = t("\(MeetingSilencePrompt.message(silentFor: seconds)) Stop the recording, or ignore this to keep going.")
        Task {
            // Same lazy permission request as `ImportNotifications.post`.
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            guard granted else {
                Logger.log("Meeting", "Silence notification not shown (not authorized)")
                return
            }
            guard mine == generation else { return }
            let content = UNMutableNotificationContent()
            content.title = title
            content.body = body
            content.sound = .default
            try? await center.add(UNNotificationRequest(identifier: identifier, content: content, trigger: nil))
        }
    }

    /// Take the notification down once the question is moot (voice resumed, answered, or stopped).
    static func clear() {
        generation += 1
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
    }
}
