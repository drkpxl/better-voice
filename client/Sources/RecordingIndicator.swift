import AppKit
import SwiftUI
import BetterVoiceCore

/// Recording indicator: a black bar "hanging" from the top of the screen, with a live audio waveform. Used only for instant dictation.
///
/// Ported from FreeFlow's (github.com/zachlatta/freeflow, MIT) RecordingOverlay:
/// - On screens with a notch, uses a "double-wing" layout: the waveform sits in a small wing to the
///   left of the notch, with a solid black mask matching the notch's width in the middle, the whole
///   thing flush with the top edge at menu-bar height, making it look like it hangs from both sides of the notch.
/// - On screens without a notch, uses a small pill centered at the top that drops down.
/// Level is adaptively normalized by LiveAudioLevelNormalizer; a single audioLevel(0...1) drives the bars.
@MainActor
final class RecordingIndicator {
    /// Shared instance so the recording HUD is a single panel — one indicator, never two at once.
    static let shared = RecordingIndicator()

    /// Which flow currently wants the "you're being recorded" HUD visible. The panel is a shared
    /// singleton but dictation and meeting recording overlap (a dictation can finish while a
    /// meeting is still capturing), so hiding is REFERENCE-COUNTED by owner: the panel only tears
    /// down once the last owner releases it. Without this, dictation's `.processing`/`.idle`
    /// `hide` would rip down the HUD mid-meeting — a privacy-relevant "recording light went out
    /// while still recording" bug.
    enum Owner {
        case dictation
        case meeting
    }
    private var owners: Set<Owner> = []

    private var window: NSPanel?
    private let state = RecordingIndicatorState()
    private var normalizer = LiveAudioLevelNormalizer()

    // Double-wing size (matches the compact waveform, avoiding collision with right-side menu bar icons).
    private let wingWidth: CGFloat = 38

    /// Show the live-recording HUD (mic/system-audio-driven waveform) on behalf of `owner`.
    /// Idempotent per owner; the first owner materializes the panel.
    func show(owner: Owner) {
        let wasEmpty = owners.isEmpty
        owners.insert(owner)
        // Only reset the normalizer/level when the panel is coming up fresh — a second owner
        // joining an already-visible HUD must not zero the level the first owner is driving.
        if wasEmpty {
            normalizer.reset()
            state.audioLevel = 0
            state.previewCommitted = ""
            state.previewProvisional = ""
            announce(t("Recording"))
        }
        ensureWindow()
    }

    private func ensureWindow() {
        guard window == nil else { return }

        let screen = NSScreen.main ?? NSScreen.screens.first!
        let geom = Geometry(screen: screen, wingWidth: wingWidth)
        let finalFrame = geom.frame

        let panel = NSPanel(
            contentRect: finalFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .screenSaver            // Floats above the menu bar, flush with the top edge
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        panel.ignoresMouseEvents = true
        panel.isMovableByWindowBackground = false

        let root = RecordingIndicatorContentView(state: state, geometry: geom)
        let host = NSHostingView(rootView: root)
        host.frame = NSRect(origin: .zero, size: finalFrame.size)
        panel.contentView = host

        // "Slides down" a short distance from off the top edge, creating the impression of hanging down.
        let hiddenFrame = NSRect(x: finalFrame.origin.x, y: screen.frame.maxY,
                                 width: finalFrame.width, height: finalFrame.height)
        panel.setFrame(hiddenFrame, display: false)
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.34, 1.56, 0.64, 1.0)
            panel.animator().setFrame(finalFrame, display: true)
        }

        self.window = panel
        Logger.log("UI", "Recording indicator shown at \(finalFrame), notch=\(geom.hasNotch)")
    }

    /// Release `owner`'s claim on the HUD. The panel only actually tears down once NO owner still
    /// wants it — so a dictation finishing while a meeting records leaves the HUD up.
    func hide(owner: Owner) {
        owners.remove(owner)
        // The live transcript belongs to dictation; a meeting keeping the HUD up mustn't keep it.
        if owner == .dictation { hidePreview() }
        guard owners.isEmpty else {
            Logger.log("UI", "Recording indicator: \(owner) released, still shown for \(owners)")
            return
        }
        if let panel = window {
            panel.orderOut(nil)
            panel.contentView = nil
            panel.close()
        }
        window = nil
        hidePreview()
        Logger.log("UI", "Recording indicator hidden")
    }

    // MARK: - Live transcript

    private var previewPanel: NSPanel?
    /// About six lines of text; longer dictations scroll, following the newest line.
    fileprivate static let previewSize = NSSize(width: 560, height: 148)

    /// Show (or update) the live transcript under the HUD: `committed` is locked text, `provisional`
    /// the open utterance's current guess, which may still change. Both empty hides it.
    func setPreview(committed: String, provisional: String) {
        guard let hud = window else { return }
        state.previewCommitted = committed
        state.previewProvisional = provisional
        guard !(committed.isEmpty && provisional.isEmpty) else { hidePreview(); return }
        guard previewPanel == nil else { return }

        // Read per dictation, so a change in Settings applies to the next one.
        let config = RuntimeConfig.shared
        state.previewAppearance = config.livePreviewAppearance
        let size = Self.previewSize
        let screen = hud.screen ?? NSScreen.main
        let visible = screen?.visibleFrame ?? hud.frame
        let frame = config.livePreviewPlacement.frame(size: size, visible: visible, indicator: hud.frame)
        let panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .screenSaver
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary]
        // Takes scroll-wheel input so you can scroll back through a long dictation. Non-activating:
        // clicking it never takes focus from the app you are dictating into.
        panel.ignoresMouseEvents = false
        let host = NSHostingView(rootView: LivePreviewView(state: state))
        host.frame = NSRect(origin: .zero, size: size)
        panel.contentView = host
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.2
            panel.animator().alphaValue = 1
        }
        previewPanel = panel
    }

    private func hidePreview() {
        state.previewCommitted = ""
        state.previewProvisional = ""
        guard let panel = previewPanel else { return }
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
        previewPanel = nil
    }

    /// VoiceOver: say what the HUD is doing, since the HUD itself is not focusable.
    func announce(_ message: String) {
        NSAccessibility.post(
            element: NSApp as Any,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ]
        )
    }

    /// Takes the raw RMS (0...1) and drives the waveform after adaptive normalization.
    func update(level rawRMS: Float) {
        guard window != nil else { return }
        state.audioLevel = normalizer.normalizedLevel(forRMS: rawRMS)
    }

    /// Switch the HUD to its post-capture appearance while the engine runs (decision 4).
    ///
    /// The HUD used to be torn down at this point, which was fine when transcription had already
    /// finished streaming by the time the hotkey was released. With batch transcription there is a real
    /// gap between "stop talking" and "text appears", and hiding the HUD across it left nothing on
    /// screen -- indistinguishable from the dictation having been dropped.
    func setTranscribing(_ transcribing: Bool) {
        guard window != nil else { return }
        state.isTranscribing = transcribing
        if transcribing {
            state.audioLevel = 0
            // The preview was a guess at work in progress; the real text is about to be inserted.
            hidePreview()
            announce(t("Transcribing"))
        }
    }
}

// MARK: - Geometry (notch/menu bar)

/// Computes the indicator window's frame and layout parameters. Ported from FreeFlow's overlayFrame logic (recording state only).
struct Geometry {
    let frame: NSRect
    let hasNotch: Bool
    let leftWingWidth: CGFloat
    let notchWidth: CGFloat
    let rightWingWidth: CGFloat
    let height: CGFloat
    let cornerRadius: CGFloat

    init(screen: NSScreen, wingWidth: CGFloat) {
        // Menu bar height (also the overlap height between the notch and the visible area).
        let menuOverlap = max(screen.frame.maxY - screen.visibleFrame.maxY, 22)
        let notch = screen.safeAreaInsets.top > 0
        self.hasNotch = notch
        self.height = menuOverlap

        if notch,
           let left = screen.auxiliaryTopLeftArea,
           let right = screen.auxiliaryTopRightArea {
            // Double-wing: [left wing][solid black notch][right wing], flush with the top, at menu-bar height.
            let nWidth = screen.frame.width - left.width - right.width
            let nLeftX = left.maxX
            self.leftWingWidth = wingWidth
            self.notchWidth = max(nWidth, 0)
            self.rightWingWidth = wingWidth
            self.cornerRadius = 14
            let panelWidth = wingWidth + notchWidth + wingWidth
            let panelX = nLeftX - wingWidth
            let panelY = screen.frame.maxY - menuOverlap
            self.frame = NSRect(x: panelX, y: panelY, width: panelWidth, height: menuOverlap)
        } else {
            // No notch: a small pill centered at the top that drops down.
            let pillWidth: CGFloat = 150
            self.leftWingWidth = 0
            self.notchWidth = 0
            self.rightWingWidth = 0
            self.cornerRadius = 12
            let x = screen.frame.midX - pillWidth / 2
            let y = screen.frame.maxY - menuOverlap
            self.frame = NSRect(x: x, y: y, width: pillWidth, height: menuOverlap)
        }
    }
}

// MARK: - State

@MainActor
@Observable
private final class RecordingIndicatorState {
    var audioLevel: Float = 0
    /// True once capture has stopped and the engine is running. The waveform has nothing to show at
    /// that point -- no audio is arriving -- so the bars switch to a "working" sweep instead of
    /// sitting frozen, which is what "stopped updating" would otherwise look like.
    var isTranscribing = false
    /// Live transcript while recording (see `LiveDictationPreview`): locked text, then the open
    /// utterance's current guess. Both empty when there is none.
    var previewCommitted = ""
    var previewProvisional = ""
    var previewAppearance: LivePreviewAppearance = .default
}

// MARK: - Content

private struct RecordingIndicatorContentView: View {
    let state: RecordingIndicatorState
    let geometry: Geometry

    var body: some View {
        if geometry.hasNotch {
            notchWings
        } else {
            // No notch to hang from: a Liquid Glass pill, which reads as part of the system UI
            // rather than a black slab over the menu bar.
            WaveformView(audioLevel: state.audioLevel, transcribing: state.isTranscribing)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .glassEffect(.regular.tint(.black.opacity(0.55)), in: pillShape)
        }
    }

    private var pillShape: UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            bottomLeadingRadius: geometry.cornerRadius,
            bottomTrailingRadius: geometry.cornerRadius
        )
    }

    /// The notch's wings stay solid black: anything else would show the seam against the notch.
    private var notchWings: some View {
        Group {
            if geometry.hasNotch {
                // Left-wing waveform + middle solid-black notch + right-wing empty space (hidden by the camera cutout).
                HStack(spacing: 0) {
                    CompactWaveformView(audioLevel: state.audioLevel, transcribing: state.isTranscribing)
                        .frame(width: geometry.leftWingWidth, height: geometry.height)
                    Color.black
                        .frame(width: geometry.notchWidth, height: geometry.height)
                    Color.clear
                        .frame(width: geometry.rightWingWidth, height: geometry.height)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black)
        .clipShape(pillShape)
    }
}

#if BENCH
extension RecordingIndicator {
    /// Render the live-transcript bubble in a real (off-screen) window and save PNGs: one with the
    /// initial text, one after `more` is appended, to check it follows the newest line.
    static func renderPreviewSnapshot(committed: String, provisional: String, more: String,
                                      appearance: LivePreviewAppearance, to base: String) async {
        let state = RecordingIndicatorState()
        state.previewCommitted = committed
        state.previewProvisional = provisional
        state.previewAppearance = appearance
        let size = previewSize
        let host = NSHostingView(rootView: LivePreviewView(state: state).background(Color(white: 0.5)))
        host.frame = NSRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: size.width, height: size.height),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        window.orderFrontRegardless()
        func capture(_ suffix: String) {
            host.layoutSubtreeIfNeeded()
            guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
            host.cacheDisplay(in: host.bounds, to: rep)
            try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: base + suffix))
        }
        try? await Task.sleep(for: .milliseconds(400))
        capture("-\(appearance.rawValue)-1.png")
        state.previewCommitted = committed + " " + provisional
        state.previewProvisional = more
        try? await Task.sleep(for: .milliseconds(600))
        capture("-\(appearance.rawValue)-2.png")
        window.close()
    }
}
#endif

/// The live transcript bubble. Short text sits at the bottom; once it overflows (about six lines)
/// it scrolls, following the newest line. Scrolling up with the trackpad pauses the following so you
/// can read back; scrolling to the bottom again resumes it. Locked text is full strength; the open
/// utterance is a little lighter because the next pass may still revise it.
///
/// Light: dark graphite on linen. Dark: white on near-black.
private struct LivePreviewView: View {
    let state: RecordingIndicatorState
    @Environment(\.colorScheme) private var systemScheme
    @State private var following = true
    @State private var atBottom = true

    private var isDark: Bool { state.previewAppearance.isDark(systemIsDark: systemScheme == .dark) }

    private var ink: Color {
        isDark ? .white : Color(red: 0x2a / 255, green: 0x2a / 255, blue: 0x2d / 255)       // graphite
    }
    /// The in-progress text: clearly a step lighter than locked text, still easy to read
    /// (about 9:1 on linen, 12:1 on near-black).
    private var pencil: Color {
        isDark ? Color(white: 0.80) : Color(red: 0x4a / 255, green: 0x4a / 255, blue: 0x50 / 255)
    }
    private var paper: Color {
        isDark ? Color(red: 0x10 / 255, green: 0x10 / 255, blue: 0x11 / 255)                // near-black
               : Color(red: 0xf4 / 255, green: 0xef / 255, blue: 0xe4 / 255)                // linen
    }
    private var edge: Color { isDark ? .white.opacity(0.10) : .black.opacity(0.10) }

    private var fullText: String { state.previewCommitted + "\u{1}" + state.previewProvisional }

    private var text: Text {
        let committed = state.previewCommitted
        let provisional = state.previewProvisional
        let gap = (!committed.isEmpty && !provisional.isEmpty) ? " " : ""
        return Text(committed).foregroundStyle(ink)
            + Text(gap + provisional).foregroundStyle(pencil)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 0) {
                    text
                        .font(.system(size: 13, weight: .regular))
                        .lineSpacing(2)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Color.clear.frame(height: 1).id(Self.end)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
            .scrollIndicators(.automatic)
            // Short text sits at the bottom edge, like a live feed.
            .defaultScrollAnchor(.bottom)
            .onScrollGeometryChange(for: Bool.self) { geo in
                geo.contentOffset.y + geo.containerSize.height >= geo.contentSize.height - 6
            } action: { _, bottom in
                atBottom = bottom
            }
            .onScrollPhaseChange { _, phase in
                // Only a user's scroll changes whether we follow: scrolled up pauses, back down resumes.
                if phase == .idle { following = atBottom }
            }
            .onChange(of: fullText) {
                guard following else { return }
                proxy.scrollTo(Self.end, anchor: .bottom)
            }
            // A soft fade at the top edge once text has scrolled under it.
            .mask(
                VStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 12)
                    Rectangle()
                }
            )
        }
        .background(
            RoundedRectangle(cornerRadius: 14)
                .fill(paper.opacity(0.97))
                .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(edge, lineWidth: 1))
                .shadow(color: .black.opacity(isDark ? 0.35 : 0.15), radius: 10, y: 3)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .padding(6)   // room for the shadow inside the panel
        .accessibilityHidden(true)   // announced via the HUD, not read on every update
    }

    private static let end = "live-preview-end"
}

// MARK: - Waveform (ported from FreeFlow, MIT)

private struct WaveformBar: View {
    let amplitude: CGFloat
    var width: CGFloat = 3
    var minHeight: CGFloat = 2
    var maxHeight: CGFloat = 18

    var body: some View {
        Capsule()
            .fill(.white)
            .frame(width: width, height: minHeight + (maxHeight - minHeight) * amplitude)
    }
}

/// 9 symmetric vertical bars (used for the no-notch pill).
private struct WaveformView: View {
    let audioLevel: Float
    var transcribing = false

    private static let barCount = 9
    private static let multipliers: [CGFloat] = [0.35, 0.55, 0.75, 0.9, 1.0, 0.9, 0.75, 0.55, 0.35]
    private static let centerIndex = CGFloat((barCount - 1) / 2)

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
            bars(pulseTime: context.date.timeIntervalSinceReferenceDate)
        }
        .frame(height: 24)
    }

    private func bars(pulseTime: TimeInterval?) -> some View {
        HStack(spacing: 2.5) {
            ForEach(0..<Self.barCount, id: \.self) { index in
                WaveformBar(amplitude: amplitude(for: index, pulseTime: pulseTime), maxHeight: 18)
                    .animation(.spring(response: response(for: index), dampingFraction: 0.88), value: audioLevel)
            }
        }
    }

    private func amplitude(for index: Int, pulseTime: TimeInterval?) -> CGFloat {
        transcribing
            ? workingAmplitude(index: index, count: Self.barCount, time: pulseTime ?? 0)
            : sharedAmplitude(level: audioLevel, multiplier: Self.multipliers[index], index: index, pulseTime: pulseTime)
    }

    private func response(for index: Int) -> Double {
        let d = abs(CGFloat(index) - Self.centerIndex) / Self.centerIndex
        return 0.18 + Double(d) * 0.06
    }
}

/// 5 compact vertical bars (used for the notch's left wing).
private struct CompactWaveformView: View {
    let audioLevel: Float
    var transcribing = false

    private static let barCount = 5
    private static let multipliers: [CGFloat] = [0.5, 0.75, 1.0, 0.75, 0.5]

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: false)) { context in
            HStack(spacing: 1.5) {
                ForEach(0..<Self.barCount, id: \.self) { index in
                    WaveformBar(
                        amplitude: transcribing
                            ? workingAmplitude(index: index, count: Self.barCount, time: context.date.timeIntervalSinceReferenceDate)
                            : sharedAmplitude(
                                level: audioLevel,
                                multiplier: Self.multipliers[index],
                                index: index,
                                pulseTime: context.date.timeIntervalSinceReferenceDate
                            ),
                        width: 2,
                        maxHeight: 14
                    )
                    .animation(.spring(response: 0.18, dampingFraction: 0.88), value: audioLevel)
                }
            }
        }
        .frame(height: 18)
    }
}

/// "Working" look while the engine runs: a single bump sweeping across the bars, clearly distinct
/// from the live, level-driven waveform so the switch from listening to transcribing is visible.
private func workingAmplitude(index: Int, count: Int, time: TimeInterval) -> CGFloat {
    let phase = (time * 1.6).truncatingRemainder(dividingBy: 1)        // 0...1, ~0.6s per sweep
    let center = phase * Double(count + 1) - 0.5
    let distance = abs(Double(index) - center)
    return CGFloat(0.12 + 0.6 * max(0, 1 - distance / 1.5))
}

/// FreeFlow's bar amplitude formula: at low levels, adds a bit of traveling wave/shimmer to make the waveform feel "alive".
private func sharedAmplitude(level: Float, multiplier: CGFloat, index: Int, pulseTime: TimeInterval?) -> CGFloat {
    let lvl = CGFloat(max(level, 0))
    let base = min(lvl * multiplier, 1.0)
    guard let pulseTime else { return base }
    let travelingWave = CGFloat(0.5 + 0.5 * sin((pulseTime * 6.2) - Double(index) * 0.78))
    let shimmer = CGFloat(0.5 + 0.5 * sin((pulseTime * 3.1) + Double(index) * 0.5))
    let pulse = travelingWave * 0.22 + shimmer * 0.06
    let saturationRelief = base * (0.74 + pulse)
    let quietPulse = (1.0 - base) * (0.04 + pulse * 0.28)
    return min(saturationRelief + quietPulse, 1.0)
}
