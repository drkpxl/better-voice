import CoreGraphics
import XCTest
@testable import BetterVoiceCore

final class LivePreviewStyleTests: XCTestCase {
    private let size = CGSize(width: 520, height: 104)
    /// A 1440x900 screen with a 25 pt menu bar and a 70 pt Dock.
    private let visible = CGRect(x: 0, y: 70, width: 1440, height: 805)
    private let indicator = CGRect(x: 645, y: 845, width: 150, height: 30)

    func testResolveFallsBackToDefaults() {
        XCTAssertEqual(LivePreviewPlacement.resolve(nil), .bottom)
        XCTAssertEqual(LivePreviewPlacement.resolve("sideways"), .bottom)
        XCTAssertEqual(LivePreviewPlacement.resolve("top"), .top)
        XCTAssertEqual(LivePreviewAppearance.resolve(nil), .system)
        XCTAssertEqual(LivePreviewAppearance.resolve("dark"), .dark)
    }

    func testTopSitsJustUnderTheIndicator() {
        let f = LivePreviewPlacement.top.frame(size: size, visible: visible, indicator: indicator)
        XCTAssertEqual(f.maxY, indicator.minY - 8)
        XCTAssertEqual(f.midX, indicator.midX)
    }

    func testMiddleIsCenteredInTheUsableArea() {
        let f = LivePreviewPlacement.middle.frame(size: size, visible: visible, indicator: indicator)
        XCTAssertEqual(f.midY, visible.midY)
    }

    func testBottomSitsJustAboveTheDock() {
        let f = LivePreviewPlacement.bottom.frame(size: size, visible: visible, indicator: indicator)
        XCTAssertEqual(f.minY, visible.minY + 24)
        XCTAssertTrue(visible.contains(f))
    }

    func testFrameStaysOnScreenHorizontally() {
        let edge = CGRect(x: 1400, y: 845, width: 40, height: 30)
        let f = LivePreviewPlacement.bottom.frame(size: size, visible: visible, indicator: edge)
        XCTAssertLessThanOrEqual(f.maxX, visible.maxX)
    }

    func testAppearance() {
        XCTAssertTrue(LivePreviewAppearance.system.isDark(systemIsDark: true))
        XCTAssertFalse(LivePreviewAppearance.system.isDark(systemIsDark: false))
        XCTAssertFalse(LivePreviewAppearance.light.isDark(systemIsDark: true))
        XCTAssertTrue(LivePreviewAppearance.dark.isDark(systemIsDark: false))
    }
}
