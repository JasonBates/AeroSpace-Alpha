@testable import AppBundle
import Common
import XCTest

@MainActor
final class ClosedWindowsCacheTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testSnapshotDoesNotCreateContainersOrReorderFocus() {
        let work = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: work.rootTilingContainer)
        TestWindow.new(id: 2, parent: work.rootTilingContainer)
        XCTAssertTrue(first.focusWindow())
        let panel = Workspace.get(byName: "panel")
        TestWindow.new(id: 3, parent: panel.floatingWindowsContainer)
        let workChildren = work.children
        let panelChildren = panel.children
        let mostRecent = work.mostRecentChild
        cacheClosedWindowIfNeeded(disappearing: [first], screenLocked: true)
        XCTAssertEqual(work.children, workChildren)
        XCTAssertEqual(panel.children, panelChildren)
        XCTAssertTrue(work.mostRecentChild === mostRecent)
        XCTAssertTrue(work.mostRecentWindowRecursive === first)
    }

    func testReusedIdCannotStealAWorkspaceWhenOtherWindowsSurvive() async throws {
        let work = globalFocus.workspace
        let preview = Workspace.get(byName: "preview")
        let editor = TestWindow.new(id: 1, parent: work.rootTilingContainer)
        let old = TestWindow.new(id: 2, parent: preview.floatingWindowsContainer)
        cacheClosedWindowIfNeeded(disappearing: [old], screenLocked: false)
        old.unbindFromParent()
        let replacement = TestWindow.new(id: 2, parent: work.floatingWindowsContainer)
        let restored = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: replacement)
        XCTAssertFalse(restored)
        XCTAssertTrue(replacement.nodeWorkspace === work)
        XCTAssertTrue(editor.nodeWorkspace === work)
    }

    func testSingleWindowCloseNeedsLockEvidenceAndRestorationIsConsumed() async throws {
        let work = globalFocus.workspace
        let old = TestWindow.new(id: 1, parent: work.floatingWindowsContainer)
        cacheClosedWindowIfNeeded(disappearing: [old], screenLocked: false)
        XCTAssertFalse(isClosedWindowCached(old.windowId))
        cacheClosedWindowIfNeeded(disappearing: [old], screenLocked: true)
        old.unbindFromParent()
        let returned = TestWindow.new(id: 1, parent: Workspace.get(byName: "other").rootTilingContainer)
        let restored = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: returned)
        XCTAssertTrue(restored)
        XCTAssertTrue(returned.parent === work.floatingWindowsContainer)
        XCTAssertFalse(isClosedWindowCached(returned.windowId))
        returned.unbindFromParent()
        let new = TestWindow.new(id: 1, parent: Workspace.get(byName: "other").rootTilingContainer)
        let reused = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: new)
        XCTAssertFalse(reused)
        XCTAssertFalse(new.isFloating)
    }

    func testLockCanLoseAndRecoverWindowsInStages() async throws {
        let work = globalFocus.workspace
        let panel = Workspace.get(byName: "panel")
        let editor = TestWindow.new(id: 1, parent: work.rootTilingContainer)
        let player = TestWindow.new(id: 2, parent: panel.floatingWindowsContainer)
        cacheClosedWindowIfNeeded(disappearing: [editor], screenLocked: true)
        editor.unbindFromParent()
        XCTAssertTrue(isClosedWindowCached(1))
        XCTAssertFalse(isClosedWindowCached(2))
        cacheClosedWindowIfNeeded(disappearing: [player], screenLocked: true)
        player.unbindFromParent()
        let other = Workspace.get(byName: "other")
        let recovered = TestWindow.new(id: 2, parent: other.rootTilingContainer)
        let restoredFirst = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: recovered)
        XCTAssertTrue(restoredFirst)
        XCTAssertTrue(recovered.parent === panel.floatingWindowsContainer)
        XCTAssertFalse(isClosedWindowCached(2))
        XCTAssertTrue(isClosedWindowCached(1))
        let late = TestWindow.new(id: 1, parent: other.rootTilingContainer)
        let restoredLast = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: late)
        XCTAssertTrue(restoredLast)
        XCTAssertTrue(late.parent === work.rootTilingContainer)
        XCTAssertTrue(recovered.parent === panel.floatingWindowsContainer)
        XCTAssertFalse(isClosedWindowCached(1))
    }

    func testOnlySimultaneousCrossAppLossCanRecoverWithoutLockSignal() {
        let work = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: work.rootTilingContainer)
        let same = TestWindow.new(id: 2, parent: work.rootTilingContainer)
        let other = TestWindow.new(id: 3, parent: work.floatingWindowsContainer, app: TestApp(pid: 42))
        cacheClosedWindowIfNeeded(disappearing: [first, other], screenLocked: false)
        XCTAssertFalse(isClosedWindowCached(1))
        cacheClosedWindowIfNeeded(disappearing: [first, same, other], screenLocked: false)
        XCTAssertTrue(isClosedWindowCached(1))
        XCTAssertTrue(isClosedWindowCached(3))
        resetClosedWindowsCache()
        other.unbindFromParent()
        cacheClosedWindowIfNeeded(disappearing: [first, same], screenLocked: false)
        XCTAssertFalse(isClosedWindowCached(1))
        XCTAssertFalse(isClosedWindowCached(3))
    }

    func testNewProcessReusingNativeIdDoesNotConsumePendingReturn() async throws {
        let work = globalFocus.workspace
        let old = TestWindow.new(id: 1, parent: work.floatingWindowsContainer, app: TestApp(pid: 55))
        old.nativeWindowIdForTest = 456
        cacheClosedWindowIfNeeded(disappearing: [old], screenLocked: true)
        old.unbindFromParent()
        // MacApp allocates a fresh opaque ID even if macOS reused the PID and native ID.
        let fresh = TestWindow.new(id: 2, parent: work.rootTilingContainer, app: TestApp(pid: 55))
        fresh.nativeWindowIdForTest = 456
        let restored = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: fresh)
        XCTAssertFalse(restored)
        XCTAssertTrue(fresh.parent === work.rootTilingContainer)
        XCTAssertFalse(isClosedWindowCached(fresh.windowId))
    }

    func testLateReturnCannotMoveReplacementForPreviouslyRestoredPanel() async throws {
        let work = globalFocus.workspace
        let side = Workspace.get(byName: "side")
        let old = TestWindow.new(id: 1, parent: side.floatingWindowsContainer)
        let late = TestWindow.new(id: 2, parent: work.floatingWindowsContainer)
        cacheClosedWindowIfNeeded(disappearing: [old, late], screenLocked: true)
        old.unbindFromParent()
        late.unbindFromParent()
        let first = TestWindow.new(id: 1, parent: work.floatingWindowsContainer)
        _ = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: first)
        XCTAssertTrue(first.nodeWorkspace === side)
        invalidateClosedWindowsCacheIfNeeded(removing: first.windowId)
        first.unbindFromParent()
        let replacement = TestWindow.new(id: 1, parent: work.floatingWindowsContainer)
        let last = TestWindow.new(id: 2, parent: work.floatingWindowsContainer)
        _ = try await restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: last)
        XCTAssertTrue(replacement.nodeWorkspace === work)
    }
}
