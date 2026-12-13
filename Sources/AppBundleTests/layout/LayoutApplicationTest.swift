@testable import AppBundle
import Common
import XCTest

@MainActor
final class LayoutApplicationTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testNestedSplitKeepsDraggedSlotAndSkipsHiddenSiblingWithoutMovingOtherWindows() throws {
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let column = TilingContainer.newVTiles(parent: root, adaptiveWeight: 800, index: INDEX_BIND_LAST)
        let top = TestWindow.new(id: 1, parent: column)
        let hidden = TestWindow.new(id: 2, parent: column)
        let bottom = TestWindow.new(id: 3, parent: column)
        let right = TestWindow.new(id: 4, parent: root, adaptiveWeight: 1120)
        hidden.lifeStatus = .invisible
        let all = try XCTUnwrap(workspace.planTiling())
        let duringDrag = try XCTUnwrap(workspace.planTiling(excluding: top.windowId))

        XCTAssertEqual(all.windows.map(\.window), [top, bottom, right])
        XCTAssertEqual(duringDrag.windows.map(\.window), [bottom, right])
        XCTAssertEqual(duringDrag.windows.map(\.placement), all.windows.dropFirst().map(\.placement))
        XCTAssertEqual(duringDrag.containers.map(\.container), [root, column])
        let update = try XCTUnwrap(duringDrag.containers.last)
        XCTAssertNil(update.cache)
        XCTAssertTrue(update.weights.isEmpty)
        XCTAssertNil(root.adaptiveLayoutProportionCache)
    }

    func testPlanningDoesNotApplyFramesOrChangeWeights() throws {
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let left = TestWindow.new(id: 1, parent: root, adaptiveWeight: 260)
        let right = TestWindow.new(id: 2, parent: root, adaptiveWeight: 540)
        config.adaptiveLayout.enabled = .constant(true)
        workspace.adaptiveWidthAdjustment = AdaptiveWidthAdjustment(columns: 3, delta: 90)
        let plan = try XCTUnwrap(workspace.planTiling())
        XCTAssertEqual(plan.windows.count, 2)
        XCTAssertEqual([left.hWeight, right.hWeight], [260, 540])
        XCTAssertNil(plan.widthAdjustment)
        XCTAssertEqual(workspace.adaptiveWidthAdjustment?.columns, 3)
        XCTAssertNil(root.adaptiveLayoutProportionCache)
        XCTAssertNil(left.lastAppliedLayoutPhysicalRect)
        XCTAssertEqual(left.setAxFrameCallCountForTest + right.setAxFrameCallCountForTest, 0)
    }

    func testEmptyWorkspaceClearsAdjustmentOnApplication() async throws {
        let workspace = globalFocus.workspace
        workspace.adaptiveWidthAdjustment = AdaptiveWidthAdjustment(columns: 2, delta: 60)
        XCTAssertNil(workspace.planTiling())
        try await workspace.layoutWorkspace()
        XCTAssertNil(workspace.adaptiveWidthAdjustment)
    }

    func testSynchronousFirstWriteCannotOverwriteNewerSiblingGeometry() async throws {
        let workspace = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let next = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let moved = Rect(topLeftX: 500, topLeftY: 80, width: 700, height: 600)
        first.onSetAxFrame = { next.setAxFrame(moved.topLeftCorner, moved.size) }
        try await workspace.layoutWorkspace()
        let actual = try await next.getAxRect(.nonCancellable)
        XCTAssertEqual(actual, moved)
        XCTAssertNil(next.lastAppliedLayoutPhysicalRect)
    }

    func testTabReplacementDropsPlannedTile() async throws {
        let workspace = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let next = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        first.onSetAxFrame = { next.invalidateNativeWindowGeometry() }
        try await workspace.layoutWorkspace()
        XCTAssertEqual(next.setAxFrameCallCountForTest, 0)
        try await workspace.layoutWorkspace()
        XCTAssertEqual(next.setAxFrameCallCountForTest, 1)
    }

    func testHiddenDuringReadDoesNotConsumePendingRestore() async throws {
        let workspace = globalFocus.workspace
        let other = Workspace.get(byName: "other")
        let panel = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer)
        let frame = Rect(topLeftX: 90, topLeftY: 70, width: 640, height: 480)
        panel.savedFloatingFrame = SavedFloatingFrame(frame, in: workspace.workspaceMonitorInfo.visibleRect)
        panel.needsFloatingFrameRestore = true
        panel.onGetAxRect = { _ = other.focusWorkspace() }
        try await workspace.layoutWorkspace()
        XCTAssertFalse(workspace.isVisible)
        XCTAssertTrue(panel.needsFloatingFrameRestore)
        XCTAssertEqual(panel.setAxFrameCallCountForTest, 0)
        _ = workspace.focusWorkspace()
        try await workspace.layoutWorkspace()
        XCTAssertFalse(panel.needsFloatingFrameRestore)
        XCTAssertEqual(panel.setAxFrameCallCountForTest, 1)
    }

    func testAlreadyCancelledSessionDoesNotWriteAnyTiles() async throws {
        let workspace = globalFocus.workspace
        let tile = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let task = Task.startUnstructured { @MainActor in
            try await workspace.layoutWorkspace()
        }
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(tile.setAxFrameCallCountForTest, 0)
    }
}
