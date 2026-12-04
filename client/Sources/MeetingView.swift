import AppKit
import SwiftUI
import UniformTypeIdentifiers
import BetterVoiceCore

/// The main window's content. A thin, declarative shell over `MeetingSession` (the state machine):
/// every screen is a view of `session.step`, and user actions call the session. The host
/// (`MeetingsRootView`) swaps in a fresh session when this one finishes.
struct MeetingView: View {
    @Bindable var session: MeetingSession

    var body: some View {
        VStack(spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(Color.brandAccent)
        // No close guard: the session belongs to `MeetingHost`, so closing the window just sends
        // processing to the background (see MeetingsWindow.swift), and a finished transcript is
        // already on disk.
    }

    @ViewBuilder
    private var content: some View {
        switch session.step {
        case .setup:
            SetupStepView(session: session)
        case .processing:
            ProcessingStepView(session: session)
        case .result:
            TranscriptResultView(session: session)
        case .failed(let msg):
            FailedStepView(session: session, message: msg)
        }
    }
}

// MARK: - Setup: choose a file

struct SetupStepView: View {
    @Bindable var session: MeetingSession
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("Import a recording"))
                    .font(.title2.weight(.semibold))
                Text(t("Transcribe an audio file on this Mac. To capture a call instead, use Start Meeting Recording in the menu bar."))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            dropZone

            VStack(alignment: .leading, spacing: 8) {
                Text(t("Who's talking?"))
                    .font(.subheadline.weight(.semibold))
                Picker("", selection: $session.speakerMode) {
                    Text(t("Multiple speakers")).tag(SpeakerMode.multi)
                    Text(t("Just me / single speaker")).tag(SpeakerMode.single)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }

            Spacer()

            HStack {
                Spacer()
                Button(t("Transcribe")) { session.begin() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(session.fileURL == nil)
            }
        }
        .padding(28)
    }

    /// The chosen file (or a drop/choose prompt). Doubles as a drop target for audio files.
    private var dropZone: some View {
        VStack(spacing: 12) {
            Image(systemName: session.fileURL == nil ? "waveform.badge.plus" : "waveform")
                .font(.system(size: 34))
                .foregroundStyle(Color.brandAccent)
                .accessibilityHidden(true)
            if let url = session.fileURL {
                Text(url.lastPathComponent)
                    .font(.body.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Button(t("Choose a different file…")) { chooseFile() }
                    .buttonStyle(.link)
            } else {
                Text(t("Drop an audio file here"))
                    .foregroundStyle(.secondary)
                Button(t("Choose File…")) { chooseFile() }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 34)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(isTargeted ? Color.brandAccent.opacity(0.12) : Color(nsColor: .controlBackgroundColor))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(
                    isTargeted ? Color.brandAccent : Color.secondary.opacity(0.3),
                    style: StrokeStyle(lineWidth: isTargeted ? 2 : 1, dash: [6, 4])
                )
        )
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            session.fileURL = url
            return true
        } isTargeted: { isTargeted = $0 }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        panel.allowedContentTypes = [.audio, .mpeg4Audio, .mp3, .wav, .aiff]
        panel.prompt = t("Choose")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.fileURL = url
    }
}

// MARK: - Processing

struct ProcessingStepView: View {
    @Bindable var session: MeetingSession

    var body: some View {
        VStack(spacing: 20) {
            Spacer()
            BrandWaveform(height: 44)
            Text(session.phase.label)
                .font(.title3.weight(.medium))
            // Transcription has true end-to-end progress (endTime/duration), so show a determinate
            // bar. Diarization only reports its *segmentation* sub-phase — embedding, clustering,
            // and phrase→speaker alignment all run AFTER that hits 100%, so a determinate bar would
            // sit misleadingly full while work continues. Use an indeterminate (animated) bar there.
            if case .identifyingSpeakers = session.phase {
                ProgressView()
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 360)
            } else {
                ProgressView(value: session.progress)
                    .progressViewStyle(.linear)
                    .frame(maxWidth: 360)
            }
            Text(t("This can take a while for long recordings. You can close this window — it keeps working and tells you when the transcript is ready."))
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 420)
            Button(t("Stop")) { if confirmStopProcessing() { session.cancel() } }
                .keyboardShortcut(.cancelAction)
                .disabled(!session.canCancel)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

// MARK: - Failed (nothing was produced)

struct FailedStepView: View {
    @Bindable var session: MeetingSession
    let message: String

    var body: some View {
        VStack(spacing: 16) {
            Spacer()
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 34))
                .foregroundStyle(.orange)
            Text(t("Couldn't transcribe this recording"))
                .font(.title3.weight(.semibold))
            Text(message)
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: 400)
            // The audio is untouched (a live recording's WAVs stay on disk), so offer the way to it.
            if let url = session.fileURL, FileManager.default.fileExists(atPath: url.path) {
                Button(t("Show Recording in Finder")) {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                }
            }
            // Nothing was produced; finishing just starts a fresh session.
            Button(t("Close")) { session.finish() }
                .keyboardShortcut(.defaultAction)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(28)
    }
}

// MARK: - Stop / quit guards for processing in flight

/// Confirm stopping a recording that is still being processed. Returns true to stop.
@MainActor
func confirmStopProcessing() -> Bool {
    NSApp.activate(ignoringOtherApps: true)
    let alert = NSAlert()
    alert.alertStyle = .warning
    alert.messageText = t("Stop transcribing?")
    alert.informativeText = t("The recording is still being processed. Stopping discards the progress so far and no transcript is made.")
    alert.addButton(withTitle: t("Stop"))
    alert.addButton(withTitle: t("Keep Going"))
    return alert.runModal() == .alertFirstButtonReturn
}

/// Quitting while a recording is being processed: ask first. Returns true to quit. A finished
/// transcript needs no such guard; it is already saved in the Transcripts folder.
@MainActor
func confirmQuitDuringProcessing(_ session: MeetingSession) -> Bool {
    guard session.hasWorkInFlight else { return true }
    guard confirmStopProcessing() else { return false }
    session.cancel()
    return true
}
