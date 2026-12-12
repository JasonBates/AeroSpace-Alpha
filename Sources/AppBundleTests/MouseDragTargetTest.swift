@testable import AppBundle
import Common
import XCTest

@MainActor
final class MouseDragTargetTest: XCTestCase {
    override func setUp() async throws {
        try await resetManipulatedWithMouseIfPossible()
        setUpWorkspacesForTests()
    }

    func testReleaseBeforeFirstDragReplyRestoresTileOnce() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        let tile = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
        window.setAxFrame(Point(x: 75, y: 60), CGSize(width: 800, height: 550))
        let target = MouseDragTarget(window)
        try await resetManipulatedWithMouseIfPossible()
        XCTAssertFalse(target.canApply(window, buttonDown: false))
        XCTAssertNil(currentlyManipulatedWithMouseWindowId)
        XCTAssertNil(window.lastAppliedLayoutPhysicalRect)
        let writes = window.setAxFrameCallCountForTest
        for _ in 0 ... 2 { try await workspace.layoutWorkspace() }
        let restored = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, tile)
        XCTAssertEqual(window.setAxFrameCallCountForTest, writes + 1)
    }

    func testOldDragCannotInvalidateNewFrameOrActInAnotherGesture() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        let target = MouseDragTarget(window)
        config.adaptiveLayout.enabled = .constant(true)
        try await workspace.layoutWorkspace()
        let fresh = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
        XCTAssertFalse(target.canApply(window, buttonDown: true))
        XCTAssertFalse(target.canApply(window, buttonDown: false))
        XCTAssertEqual(window.lastAppliedLayoutPhysicalRect, fresh)

        let old = MouseDragTarget(window)
        MouseDragTarget.beginGesture()
        XCTAssertFalse(old.canApply(window, buttonDown: true))
        XCTAssertFalse(old.canApply(window, buttonDown: false))
        XCTAssertEqual(window.lastAppliedLayoutPhysicalRect, fresh)
    }

    func testRemapDuringResizeReadDoesNotStartDragOnReplacement() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        let frame = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
        window.onGetAxRect = {
            window.invalidateNativeWindowGeometry()
            window.applyTiledFrame(frame)
        }
        try await resizeWithMouse(window)
        XCTAssertNil(currentlyManipulatedWithMouseWindowId)
        XCTAssertEqual(window.lastAppliedLayoutPhysicalRect, frame)
    }
}
