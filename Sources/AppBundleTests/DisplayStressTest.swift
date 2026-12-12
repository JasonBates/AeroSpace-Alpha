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

    func testCancelLiveResizeDuringWakeAndRestorePortraitWorkspace() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        config.gaps.inner.horizontal = .constant(13)
        let portrait = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 2, name: "Portrait",
            rect: Rect(topLeftX: -901, topLeftY: -593, width: 901, height: 1601), isMain: false,
        )
        var docked = portrait
        docked.visibleFrame = Rect(topLeftX: -851, topLeftY: -562, width: 851, height: 1570)
        let day = LifecycleScenario(monitors: [compact, portrait])
        let home = compact.visibleWorkspace
        day.open(in: home.rootTilingContainer)
        let workspace = Workspace.get(byName: "portrait")
        XCTAssertTrue(portrait.setVisibleWorkspace(workspace))
        let left = day.open(in: workspace.rootTilingContainer)
        let right = day.open(in: workspace.rootTilingContainer)
        try await day.command("focus --window-id \(left.windowId)")
        let original = try await day.frames([left, right])
        for cycle in 0 ..< 12 {
            MouseDragTarget.beginGesture()
            left.setAxFrame(nil, CGSize(width: original[0].width + CGFloat(20 + cycle), height: original[0].height))
            try await resizeWithMouse(left)
            XCTAssertEqual(currentlyManipulatedWithMouseWindowId, left.windowId)
            XCTAssertGreaterThan(left.getWeight(.h), right.getWeight(.h))
            let pending = MouseDragTarget(left)
            try await day.step("screen list empty \(cycle)") { setMonitorInfosForTests([]) }
            try await day.step("laptop alone \(cycle)") { setMonitorInfosForTests([compact]) }
            XCTAssertTrue(compact.visibleWorkspace === workspace)
            XCTAssertTrue(globalFocus.windowOrNil === left)
            try await day.command("balance-sizes")
            XCTAssertNil(currentlyManipulatedWithMouseWindowId)
            let balanced = try await day.frames([left, right])
            XCTAssertEqual(balanced[0].width, balanced[1].width, accuracy: 0.001)
            XCTAssertGreaterThanOrEqual(balanced[0].minX, compact.visibleRect.minX)
            XCTAssertLessThanOrEqual(balanced[1].maxX, compact.visibleRect.maxX)
            try await resizeWithMouse(left, target: pending)
            XCTAssertNil(currentlyManipulatedWithMouseWindowId)
            try await resetManipulatedWithMouseIfPossible()
            try await day.step("portrait returns with Dock \(cycle)") { setMonitorInfosForTests([docked, compact]) }
            XCTAssertTrue(docked.visibleWorkspace === workspace)
            XCTAssertTrue(compact.visibleWorkspace === home)
            let shifted = try await day.frames([left, right])
            XCTAssertGreaterThanOrEqual(shifted[0].minX, docked.visibleRect.minX)
            XCTAssertLessThanOrEqual(shifted[1].maxX, docked.visibleRect.maxX)
            XCTAssertEqual(shifted[0].maxX + 13, shifted[1].minX, accuracy: 0.001)
            try await day.step("Dock hidden again \(cycle)") {
                monitorInfosForTests = [compact, portrait]
                gcMonitors()
            }
            XCTAssertTrue(globalFocus.windowOrNil === left)
            XCTAssertNil(workspaceNameToHomeMonitorPoint[workspace.name])
            try await day.assertFrames([left, right], equalTo: original)
        }
        day.report("portrait-wake-cancel-resize")
    }

    func testRepeatedNormalLayoutAcrossDisplaySizesAndUnachievableMinimums() async throws {
        config.adaptiveLayout.enabled = .constant(false)
        let day = LifecycleScenario(monitors: [compact, external])
        let workspace = Workspace.get(byName: "external")
        XCTAssertTrue(external.setVisibleWorkspace(workspace))
        let windows = (0 ..< 7).map { _ in day.open(in: workspace.rootTilingContainer) }
        for (index, window) in windows.enumerated() {
            window.observedMinimumSize = ObservedMinimumSize(width: CGFloat(150 + index * 25))
        }
        for gap in [0, 17, 91] {
            config.gaps.inner.horizontal = .constant(gap)
            for width: CGFloat in [1920, 723, 320, 851, 1366, 393, 1920] {
                let context = "gap=\(gap), width=\(width)"
                let display = LifecycleMonitor(
                    monitorAppKitNsScreenScreensId: 2, name: "External",
                    rect: Rect(topLeftX: -1920, topLeftY: -307, width: width, height: 1080), isMain: false,
                )
                setMonitorInfosForTests([compact, display])
                try await workspace.layoutWorkspace()
                let frames = try await day.frames(windows)
                XCTAssertEqual(frames[0].minX, display.rect.minX, accuracy: 0.001, context)
                XCTAssertEqual(frames[6].maxX, display.rect.maxX, accuracy: 0.001, context)
                XCTAssertTrue(frames.allSatisfy { $0.width >= 0.999 }, context)
                for (left, right) in zip(frames, frames.dropFirst()) {
                    XCTAssertLessThanOrEqual(left.maxX, right.minX + 0.001, context)
                }
                for _ in 0 ..< 8 { try await workspace.layoutWorkspace() }
                try await day.assertFrames(windows, equalTo: frames)
            }
        }
    }
}
