import CoreGraphics
import Foundation

/// Where the live transcript bubble sits on screen. Persisted under `live_preview_position`.
public enum LivePreviewPlacement: String, CaseIterable, Sendable {
    /// Just under the recording indicator at the top of the screen.
    case top
    /// Centered on the screen.
    case middle
    /// Just above the Dock (the bottom of the usable screen area).
    case bottom

    public static let `default`: LivePreviewPlacement = .bottom

    public static func resolve(_ raw: String?) -> LivePreviewPlacement {
        raw.flatMap(LivePreviewPlacement.init(rawValue:)) ?? .default
    }

    /// The bubble's frame, in screen coordinates (origin bottom-left).
    /// - Parameters:
    ///   - size: the bubble's size.
    ///   - visible: the screen's usable area (`NSScreen.visibleFrame`: below the menu bar, above the Dock).
    ///   - indicator: the recording indicator's frame, when one is showing (used by `.top`).
    ///   - margin: gap to the indicator or the Dock.
    public func frame(size: CGSize, visible: CGRect, indicator: CGRect?, margin: CGFloat = 8) -> CGRect {
        let x = (indicator?.midX ?? visible.midX) - size.width / 2
        let clampedX = min(max(x, visible.minX), visible.maxX - size.width)
        let y: CGFloat
        switch self {
        case .top:
            let below = indicator?.minY ?? visible.maxY
            y = below - size.height - margin
        case .middle:
            y = visible.midY - size.height / 2
        case .bottom:
            y = visible.minY + margin * 3
        }
        return CGRect(x: clampedX, y: y, width: size.width, height: size.height)
    }
}

/// Light, dark, or follow the system. Persisted under `live_preview_appearance`.
public enum LivePreviewAppearance: String, CaseIterable, Sendable {
    case system
    case light
    case dark

    public static let `default`: LivePreviewAppearance = .system

    public static func resolve(_ raw: String?) -> LivePreviewAppearance {
        raw.flatMap(LivePreviewAppearance.init(rawValue:)) ?? .default
    }

    /// Whether to draw dark, given whether the system is in dark mode.
    public func isDark(systemIsDark: Bool) -> Bool {
        switch self {
        case .system: return systemIsDark
        case .light: return false
        case .dark: return true
        }
    }
}
