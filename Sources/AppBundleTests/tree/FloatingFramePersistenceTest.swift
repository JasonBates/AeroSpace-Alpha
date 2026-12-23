@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class FloatingFramePersistenceTest: XCTestCase {
    private let original = Rect(topLeftX: -1169, topLeftY: 78, width: 1147, height: 1337)
    private let recentered = Rect(topLeftX: -1915, topLeftY: 40, width: 1270, height: 1389)

    private func desktop(height: CGFloat = 1440) -> Workspace {
        setUpWorkspacesForTests()
        let left = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 2, name: "Left",
            rect: Rect(topLeftX: -2560, topLeftY: 0, width: 2560, height: height), isMain: false,
        )
        setMonitorInfosForTests(lifecycleMonitors(1) + [left])
        let work = Workspace.get(byName: "work")
        XCTAssertTrue(left.setVisibleWorkspace(work))
        return work
    }

    private func saveFloatingWindow() async throws -> PersistedLayout {
        let work = desktop()
        let panel = TestWindow.new(id: 1, parent: work.floatingWindowsContainer, rect: original)
        panel.nativeWindowIdForTest = 42
        try await work.layoutWorkspace()
        return try JSONDecoder().decode(PersistedLayout.self, from: JSONEncoder().encode(capturePersistedLayout()))
    }

    func testRestoreReversesQuitRecenteringForSameNativeWindow() async throws {
        let saved = try await saveFloatingWindow()
        let work = desktop()
        let panel = TestWindow.new(id: 2, parent: work.rootTilingContainer, rect: recentered)
        panel.nativeWindowIdForTest = 42
        try await applyPersistedLayout(saved, to: [panel])
        try await work.layoutWorkspace()
        XCTAssertTrue(panel.parent === work.floatingWindowsContainer)
        let restored = try await panel.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, original)
    }

    func testMovingOnlyThePanelChangesTheSavedLayoutAndTheNextRestore() async throws {
        let work = desktop()
        let panel = TestWindow.new(id: 1, parent: work.floatingWindowsContainer, rect: original)
        panel.nativeWindowIdForTest = 42
        try await work.layoutWorkspace()
        let first = capturePersistedLayout()
        let moved = Rect(topLeftX: -1495, topLeftY: 50, width: original.width, height: original.height)
        panel.setAxFrame(moved.topLeftCorner, nil)
        try await work.layoutWorkspace()
        let latest = capturePersistedLayout()
        XCTAssertNotEqual(first, latest)

        let restarted = desktop()
        let found = TestWindow.new(id: 2, parent: restarted.floatingWindowsContainer, rect: recentered)
        found.nativeWindowIdForTest = 42
        try await applyPersistedLayout(latest, to: [found])
        try await restarted.layoutWorkspace()
        let frame = try await found.getAxRect(.nonCancellable)
        XCTAssertEqual(frame, moved)
    }

    func testLatePlacementAppliesOnceAndOnlyToTheOwningProcess() async throws {
        let saved = try await saveFloatingWindow()
        let work = desktop()
        resetPersistedLayoutStateForTests(pending: saved)
        let otherApp = TestApp(pid: 555, bundleId: "test.other")
        let other = TestWindow.new(id: 2, parent: work.floatingWindowsContainer, rect: recentered, app: otherApp)
        other.nativeWindowIdForTest = 42
        let rejected = try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: other)
        XCTAssertFalse(rejected)
        XCTAssertEqual(other.setAxFrameCallCountForTest, 0)
        other.unbindFromParent()

        let late = TestWindow.new(id: 3, parent: work.rootTilingContainer, rect: recentered)
        late.nativeWindowIdForTest = 42
        let accepted = try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: late)
        XCTAssertTrue(accepted)
        try await work.layoutWorkspace()
        let restored = try await late.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, original)
        late.setAxFrame(recentered.topLeftCorner, recentered.size)
        let again = try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: late)
        XCTAssertFalse(again)
        try await work.layoutWorkspace()
        let afterMove = try await late.getAxRect(.nonCancellable)
        XCTAssertEqual(afterMove, recentered)
    }

    func testLateHiddenWindowKeepsItsSavedWorkspaceWithoutBeingRevealed() async throws {
        let saved = try await saveFloatingWindow()
        let work = desktop()
        resetPersistedLayoutStateForTests(pending: saved)
        let other = Workspace.get(byName: "other")
        let panel = TestWindow.new(id: 2, parent: other.macOsNativeHiddenAppsWindowsContainer, rect: recentered)
        panel.nativeWindowIdForTest = 42

        let restored = try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: panel)
        XCTAssertTrue(restored)
        XCTAssertTrue(panel.parent === work.macOsNativeHiddenAppsWindowsContainer)
        XCTAssertEqual(panel.setAxFrameCallCountForTest, 0)
    }

    func testPromotedPopupRecoversItsSavedWorkspaceAndFloatingFrame() async throws {
        let saved = try await saveFloatingWindow()
        let work = desktop()
        resetPersistedLayoutStateForTests(pending: saved)
        let panel = TestWindow.new(id: 2, parent: macosPopupWindowsContainer, rect: recentered)
        defer { forgetWindowWorkspace(panel.windowId) }
        panel.nativeWindowIdForTest = 42
        let initial = try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: panel)
        XCTAssertFalse(initial)
        XCTAssertTrue(panel.parent === macosPopupWindowsContainer)
        XCTAssertEqual(panel.setAxFrameCallCountForTest, 0)

        let other = Workspace.get(byName: "other")
        panel.bind(to: other.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let promoted = try await restorePersistedPlacementIfNeeded(newlyDetectedWindow: panel)
        XCTAssertTrue(promoted)
        XCTAssertTrue(panel.parent === work.floatingWindowsContainer)
        try await work.layoutWorkspace()
        let restored = try await panel.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, original)
    }

    func testRestoredPanelFitsShorterDisplay() async throws {
        let saved = try await saveFloatingWindow()
        let work = desktop(height: 900)
        let panel = TestWindow.new(id: 2, parent: work.rootTilingContainer, rect: recentered)
        panel.nativeWindowIdForTest = 42
        try await applyPersistedLayout(saved, to: [panel])
        try await work.layoutWorkspace()
        let restored = try await panel.getAxRect(.nonCancellable)
        let frame = try XCTUnwrap(restored)
        XCTAssertEqual(frame.width, original.width)
        XCTAssertGreaterThanOrEqual(frame.minY, 0)
        XCTAssertLessThanOrEqual(frame.maxY, 900)
        XCTAssertTrue(panel.isFloating)
    }

    func testRetiledWindowDoesNotReplayItsOldFloatingFrame() async throws {
        let work = desktop()
        let panel = TestWindow.new(id: 1, parent: work.floatingWindowsContainer, rect: original)
        panel.nativeWindowIdForTest = 42
        try await work.layoutWorkspace()
        panel.bind(to: work.rootTilingContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        try await work.layoutWorkspace()
        let saved = capturePersistedLayout()

        let restarted = desktop()
        let tile = TestWindow.new(id: 2, parent: restarted.floatingWindowsContainer, rect: recentered)
        tile.nativeWindowIdForTest = 42
        try await applyPersistedLayout(saved, to: [tile])
        XCTAssertFalse(tile.isFloating)
        XCTAssertEqual(tile.setAxFrameCallCountForTest, 0)
        try await restarted.layoutWorkspace()
        let frame = try await tile.getAxRect(.nonCancellable)
        XCTAssertNotEqual(frame, original)
    }

    func testHiddenFrameWaitsForRevealAndSurvivesAnotherSave() async throws {
        let saved = try await saveFloatingWindow()
        let work = desktop()
        let panel = TestWindow.new(id: 2, parent: work.rootTilingContainer, rect: recentered)
        panel.nativeWindowIdForTest = 42
        try await applyPersistedLayout(saved, to: [panel])
        panel.isHiddenInCornerForTest = true
        panel.setAxFrame(Point(x: -1, y: 1439), nil)
        let writes = panel.setAxFrameCallCountForTest
        try await work.layoutWorkspace()
        XCTAssertEqual(panel.setAxFrameCallCountForTest, writes)
        XCTAssertEqual(capturePersistedLayout(), saved)
        panel.isHiddenInCornerForTest = false
        try await work.layoutWorkspace()
        let frame = try await panel.getAxRect(.nonCancellable)
        XCTAssertEqual(frame, original)
        panel.setAxFrame(recentered.topLeftCorner, recentered.size)
        try await work.layoutWorkspace()
        let moved = try await panel.getAxRect(.nonCancellable)
        XCTAssertEqual(moved, recentered)
    }

    func testOlderLayoutWithoutFrameLeavesLiveGeometryAlone() async throws {
        let work = desktop()
        let panel = TestWindow.new(id: 1, parent: work.floatingWindowsContainer, rect: original)
        panel.nativeWindowIdForTest = 42
        let data = try JSONEncoder().encode(capturePersistedLayout())
        XCTAssertFalse(String(decoding: data, as: UTF8.self).contains("floatingFrame"))
        let saved = try JSONDecoder().decode(PersistedLayout.self, from: data)
        let restarted = desktop()
        let found = TestWindow.new(id: 2, parent: restarted.rootTilingContainer, rect: recentered)
        found.nativeWindowIdForTest = 42
        try await applyPersistedLayout(saved, to: [found])
        try await restarted.layoutWorkspace()
        XCTAssertTrue(found.isFloating)
        XCTAssertEqual(found.setAxFrameCallCountForTest, 0)
    }

    func testFocusModeAndNativeReplacementDoNotLeakTemporaryFrames() async throws {
        let work = desktop()
        let panel = TestWindow.new(id: 1, parent: work.floatingWindowsContainer, rect: original)
        panel.nativeWindowIdForTest = 42
        XCTAssertTrue(panel.focusWindow())
        try await work.layoutWorkspace()
        let saved = capturePersistedLayout()
        let started = await FocusMode.shared.start(window: panel, workspace: work, stayOnMonitor: true)
        defer { FocusMode.shared.stop() }
        XCTAssertTrue(started)
        try await work.layoutWorkspace()
        XCTAssertEqual(capturePersistedLayout(), saved)
        panel.invalidateNativeWindowGeometry()
        panel.nativeWindowIdForTest = 43
        XCTAssertNil(panel.savedFloatingFrame)
        XCTAssertFalse(panel.needsFloatingFrameRestore)
    }
}
