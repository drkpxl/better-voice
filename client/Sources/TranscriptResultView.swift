import AppKit
import SwiftUI
import BetterVoiceCore

/// The one result screen: the transcript as Markdown, read-only and selectable, with Copy and
/// Save…, and the remote speakers named inline in a side list. Editing a name re-renders the
/// transcript live; voice profiles are learned when the user copies, saves or finishes, not on
/// every keystroke (`MeetingSession.commitSpeakerNames`).
struct TranscriptResultView: View {
    @Bindable var session: MeetingSession

    /// Which button last did its job, for the brief "Copied" / "Saved" confirmation.
    private enum Confirmation { case copied, saved }
    @State private var confirmation: Confirmation?
    @State private var confirmationReset: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                TranscriptTextView(markdown: session.markdown)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                if !session.speakers.isEmpty {
                    Divider()
                    speakersList
                        .frame(width: 300)
                }
            }
            Divider()
            footer
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Text(session.title)
                .font(.title3.weight(.semibold))
                .lineLimit(1)
                .truncationMode(.middle)
            Spacer(minLength: 12)
            Button {
                session.copyMarkdown()
                flash(.copied)
            } label: {
                Label(confirmation == .copied ? t("Copied") : t("Copy"),
                      systemImage: confirmation == .copied ? "checkmark" : "doc.on.doc")
                    .frame(minWidth: 70)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("c", modifiers: [.command, .shift])
            .help(t("Copy the whole transcript as Markdown"))

            Button {
                if session.saveWithPanel() != nil { flash(.saved) }
            } label: {
                Label(confirmation == .saved ? t("Saved") : t("Save…"),
                      systemImage: confirmation == .saved ? "checkmark" : "square.and.arrow.down")
                    .frame(minWidth: 70)
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .help(t("Save the transcript as a Markdown file"))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: Speakers

    private var speakersList: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text(t("Speakers"))
                    .font(.headline)
                Text(t("Name each voice. Names update the transcript as you type, and Better Voice remembers the voices for next time."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(16)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach($session.speakers) { $speaker in
                        speakerCard($speaker)
                    }
                }
                .padding(16)
            }
        }
    }

    @ViewBuilder
    private func speakerCard(_ speaker: Binding<MeetingSession.SpeakerDraft>) -> some View {
        let quotes = speaker.wrappedValue.quotes
        VStack(alignment: .leading, spacing: 8) {
            Text("\(t("Speaker")) \(speaker.wrappedValue.id)")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.brandAccent)
            TextField(t("Name"), text: speaker.name)
                .textFieldStyle(.roundedBorder)
            if speaker.wrappedValue.suggestedName != nil {
                Text(t("Recognized from a previous meeting — edit if this is wrong."))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            ForEach(Array(quotes.enumerated()), id: \.offset) { _, quote in
                Text("“\(quote)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            savedStatus
            Spacer()
            Button(t("Done")) { session.finish() }
                .keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    /// Where the transcript is, in plain words: the file the user saved if they did, otherwise the
    /// automatic copy — and a warning if even that couldn't be written.
    @ViewBuilder
    private var savedStatus: some View {
        if let error = session.safetyCopyError {
            Label(t("Couldn't keep an automatic copy: \(error). Use Save… to keep this transcript."), systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        } else if let saved = session.savedURL {
            Label(t("Saved as \(saved.lastPathComponent)"), systemImage: "checkmark.circle")
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(t("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([saved]) }
                .buttonStyle(.link)
                .font(.caption)
        } else if let copy = session.safetyCopyURL {
            Text(t("A copy is kept in the Transcripts folder."))
                .font(.caption)
                .foregroundStyle(.secondary)
            Button(t("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([copy]) }
                .buttonStyle(.link)
                .font(.caption)
        }
    }

    private func flash(_ kind: Confirmation) {
        confirmation = kind
        confirmationReset?.cancel()
        confirmationReset = Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            confirmation = nil
        }
    }
}

// MARK: - Read-only Markdown text

/// The transcript's Markdown source in a scrollable, selectable, read-only text view, lightly
/// styled so the structure reads at a glance: the `# title`, the `###` speaker headings, the
/// metadata lines and the `MM:SS` stamps. The markers stay visible, so selecting and copying
/// yields Markdown, the same as the Copy button.
///
/// A plain `NSTextView` rather than the CodeMirror web view: no page to load, native selection and
/// scrolling, and it stays fast on a multi-hour transcript.
struct TranscriptTextView: NSViewRepresentable {
    let markdown: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSTextView.scrollableTextView()
        scrollView.hasVerticalScroller = true
        scrollView.drawsBackground = false
        guard let textView = scrollView.documentView as? NSTextView else { return scrollView }
        textView.isEditable = false
        textView.isSelectable = true
        textView.drawsBackground = false
        textView.textContainerInset = NSSize(width: 20, height: 16)
        textView.setAccessibilityLabel(t("Transcript"))
        apply(markdown, to: textView, coordinator: context.coordinator)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView,
              context.coordinator.shownMarkdown != markdown else { return }
        // A rename re-renders the whole document; keep the reader where they were.
        let origin = scrollView.contentView.bounds.origin
        apply(markdown, to: textView, coordinator: context.coordinator)
        scrollView.contentView.scroll(to: origin)
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    private func apply(_ markdown: String, to textView: NSTextView, coordinator: Coordinator) {
        textView.textStorage?.setAttributedString(Self.styled(markdown))
        coordinator.shownMarkdown = markdown
    }

    final class Coordinator {
        var shownMarkdown: String?
    }

    // MARK: Styling

    private static let bodyFont = NSFont.systemFont(ofSize: 13)
    private static let stampFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)

    private static func styled(_ markdown: String) -> NSAttributedString {
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 2
        paragraph.paragraphSpacing = 2

        let body: [NSAttributedString.Key: Any] = [
            .font: bodyFont, .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let muted: [NSAttributedString.Key: Any] = [
            .font: bodyFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
        ]
        let stamp: [NSAttributedString.Key: Any] = [
            .font: stampFont, .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: paragraph,
        ]
        let titleAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 20, weight: .bold), .foregroundColor: NSColor.labelColor, .paragraphStyle: paragraph,
        ]
        let headingAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 14, weight: .semibold), .foregroundColor: NSColor.brandAccent, .paragraphStyle: paragraph,
        ]

        let out = NSMutableAttributedString()
        var inHeader = true   // title + metadata, up to the first `---`
        let lines = markdown.split(separator: "\n", omittingEmptySubsequences: false)
        for (index, line) in lines.enumerated() {
            let text = String(line)
            let terminator = index < lines.count - 1 ? "\n" : ""

            if inHeader {
                if text.hasPrefix("# ") {
                    out.append(NSAttributedString(string: text + terminator, attributes: titleAttrs))
                } else {
                    out.append(NSAttributedString(string: text + terminator, attributes: muted))
                    if text == "---" { inHeader = false }
                }
            } else if text.hasPrefix("### ") {
                out.append(NSAttributedString(string: text + terminator, attributes: headingAttrs))
            } else if text.hasPrefix("`"), let close = text.dropFirst().firstIndex(of: "`") {
                // "`MM:SS` words": the stamp (backticks included) muted, the words in body type.
                let split = text.index(after: close)
                out.append(NSAttributedString(string: String(text[..<split]), attributes: stamp))
                out.append(NSAttributedString(string: String(text[split...]) + terminator, attributes: body))
            } else {
                out.append(NSAttributedString(string: text + terminator, attributes: body))
            }
        }
        return out
    }
}
