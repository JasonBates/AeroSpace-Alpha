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
        XCTAssertEqual(frames[1].maxX, compact.visibleRect.maxX, accuracy: 0.001)
        try await workspace.layoutWorkspace()
        try await day.assertFrames([left, right], equalTo: frames)
    }
    func testRepeatedPortraitLayoutSuppressesUnchangedFrames() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        let portrait = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 2, name: "Portrait",
            rect: Rect(topLeftX: -723, topLeftY: -307, width: 723, height: 1280), isMain: false,
        )
        let day = LifecycleScenario(monitors: [compact, portrait])
        let workspace = Workspace.get(byName: "external")
        XCTAssertTrue(portrait.setVisibleWorkspace(workspace))
        let left = day.open(in: workspace.rootTilingContainer)
        let right = day.open(in: workspace.rootTilingContainer)
        try await day.command("focus --window-id \(left.windowId)")
        try await day.command("resize width +70")
        for _ in 0 ..< 3 { try await workspace.layoutWorkspace() }
        let writes = [left, right].map(\.setAxFrameCallCountForTest)
        let frames = try await day.frames([left, right])
        for _ in 0 ..< 32 { try await workspace.layoutWorkspace() }
        try await day.assertFrames([left, right], equalTo: frames)
        XCTAssertEqual([left, right].map(\.setAxFrameCallCountForTest), writes)
    }
    func testUnplugPreservesUnequalProportionsWhenOrdinaryShrinkWouldCollapseATile() async throws {
        config.adaptiveLayout.enabled = .constant(false)
        config.gaps.inner.horizontal = .constant(20)
        let day = LifecycleScenario(monitors: [compact, external])
        let workspace = Workspace.get(byName: "external")
        XCTAssertTrue(external.setVisibleWorkspace(workspace))
        let left = day.open(in: workspace.rootTilingContainer)
        let right = day.open(in: workspace.rootTilingContainer)
        try await day.command("focus --window-id \(left.windowId)")
        try await day.command("resize width +450")
        let proportion = left.getWeight(.h) / external.width
        setMonitorInfosForTests([compact])
        try await workspace.layoutWorkspace()
        let frames = try await day.frames([left, right])
        XCTAssertEqual(left.getWeight(.h), proportion * compact.width, accuracy: 0.001)
        XCTAssertEqual(frames[0].minX, 0, accuracy: 0.001)
        XCTAssertEqual(frames[0].maxX + 20, frames[1].minX, accuracy: 0.001)
        XCTAssertEqual(frames[1].maxX, compact.width, accuracy: 0.001)
        try await workspace.layoutWorkspace()
        try await day.assertFrames([left, right], equalTo: frames)
    }

    func testNarrowDisplayCapsExcessiveGapsInNormalLayout() async throws {
        config.adaptiveLayout.enabled = .constant(false)
        config.gaps.inner.horizontal = .constant(90)
        let small = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 1, name: "Small",
            rect: Rect(topLeftX: 0, topLeftY: 0, width: 320, height: 480), isMain: true,
        )
        let day = LifecycleScenario(monitors: [small])
        let workspace = globalFocus.workspace
        let windows = (0 ..< 5).map { _ in day.open(in: workspace.rootTilingContainer) }
        try await workspace.layoutWorkspace()
        let frames = try await day.frames(windows)
        XCTAssertTrue(frames.allSatisfy { $0.width >= 1 }, "\(frames)")
        XCTAssertEqual(frames[0].minX, 0, accuracy: 0.001)
        XCTAssertEqual(frames[4].maxX, small.width, accuracy: 0.001)
        for (left, right) in zip(frames, frames.dropFirst()) {
            XCTAssertEqual(right.minX - left.maxX, (small.width - 5) / 4, accuracy: 0.001)
        }
        try await workspace.layoutWorkspace()
        try await day.assertFrames(windows, equalTo: frames)
    }

    func testOrdinaryShrinkKeepsViableUnequalSplitEvenWhenMinimumsCannotFit() async throws {
        config.adaptiveLayout.enabled = .constant(false)
        let day = LifecycleScenario(monitors: [compact, external])
        let workspace = Workspace.get(byName: "external")
        XCTAssertTrue(external.setVisibleWorkspace(workspace))
        let left = day.open(in: workspace.rootTilingContainer)
        let right = day.open(in: workspace.rootTilingContainer)
        try await day.command("focus --window-id \(left.windowId)")
        try await day.command("resize width +100")
        left.observedMinimumSize = ObservedMinimumSize(width: 420)
        right.observedMinimumSize = ObservedMinimumSize(width: 420)
        setMonitorInfosForTests([compact])
        for _ in 0 ..< 2 { try await workspace.layoutWorkspace() }
        XCTAssertEqual(left.getWeight(.h), 500)
        XCTAssertEqual(right.getWeight(.h), 300)
    }
}
