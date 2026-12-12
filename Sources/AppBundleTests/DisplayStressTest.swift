@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class DisplayStressTest: XCTestCase {
    override func setUp() async throws {
        try await resetManipulatedWithMouseIfPossible()
        setUpWorkspacesForTests()
        workspaceFocusHold = nil
        updateFocusCache(nil)
    }

    override func tearDown() async throws {
        try await resetManipulatedWithMouseIfPossible()
        workspaceFocusHold = nil
        updateFocusCache(nil)
    }

    private let compact = LifecycleMonitor(
        monitorAppKitNsScreenScreensId: 1, name: "Compact",
        rect: Rect(topLeftX: 0, topLeftY: 0, width: 800, height: 600), isMain: true,
    )
    private let external = LifecycleMonitor(
        monitorAppKitNsScreenScreensId: 2, name: "External",
        rect: Rect(topLeftX: -1920, topLeftY: -307, width: 1920, height: 1080), isMain: false,
    )

    func testUnplugAfterUnequalSplitWhenLearnedMinimumsNoLongerFit() async throws {
        config.adaptiveLayout.enabled = .constant(false)
        let day = LifecycleScenario(monitors: [compact, external])
        let workspace = Workspace.get(byName: "external")
        XCTAssertTrue(external.setVisibleWorkspace(workspace))
        let left = day.open(in: workspace.rootTilingContainer)
        let right = day.open(in: workspace.rootTilingContainer)
        try await day.command("focus --window-id \(left.windowId)")
        try await day.command("resize width +450")
        left.observedMinimumSize = ObservedMinimumSize(width: 420)
        right.observedMinimumSize = ObservedMinimumSize(width: 420)
        try await workspace.layoutWorkspace()
        XCTAssertEqual(left.getWeight(.h), 1410)
        XCTAssertEqual(right.getWeight(.h), 510)
        setMonitorInfosForTests([compact])
        try await workspace.layoutWorkspace()
        let frames = try await day.frames([left, right])
        XCTAssertGreaterThan(right.getWeight(.h), 0)
        XCTAssertGreaterThan(frames[1].width, 0)
        XCTAssertLessThanOrEqual(frames[0].maxX, compact.visibleRect.maxX)
    }
}
