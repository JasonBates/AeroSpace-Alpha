@testable import AppBundle
import Common
import XCTest

@MainActor
final class DesktopRecoveryTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.automaticallyUnhideMacosHiddenApps = true
        for child in macosMinimizedWindowsContainer.children + macosPopupWindowsContainer.children {
            child.unbindFromParent()
        }
    }

    func testUnlockReappliesTilesAfterDisplayReconnectAndLateWindowMovement() async throws {
        let workspace = globalFocus.workspace
        let left = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let right = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        setMonitorInfosForTests(lifecycleMonitors(1))
        try await workspace.layoutWorkspace()
        let display = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 5, name: "External",
            rect: Rect(topLeftX: 0, topLeftY: 0, width: 3008, height: 1692), isMain: true,
        )
        setMonitorInfosForTests([display])
        config.adaptiveLayout.enabled = .constant(true)
        try await workspace.layoutWorkspace()
        let target = try XCTUnwrap(left.lastAppliedLayoutPhysicalRect)
        let neighbor = try XCTUnwrap(right.lastAppliedLayoutPhysicalRect)

        // macOS moved one native window while locked. An ordinary layout still sees a cache hit.
        let displaced = Point(x: 1000, y: 60)
        left.setAxFrame(displaced, target.size)
        try await workspace.layoutWorkspace()
        let before = try await left.getAxRect(.nonCancellable)
        XCTAssertEqual(before?.topLeftCorner, displaced)

        // Keep synthetic notifications inside this test process.
        let distributed = NotificationCenter()
        let immediate = XCTestExpectation(description: "Unlock schedules an early layout")
        let settled = XCTestExpectation(description: "Recheck after the unlock animation")
        GlobalObserver.observeScreenChanges(workspace: NotificationCenter(), application: NotificationCenter(), distributed: distributed) { name, early in
            XCTAssertEqual(name, "com.apple.screenIsUnlocked")
            XCTAssertNil(left.lastAppliedLayoutPhysicalRect)
            XCTAssertNil(right.lastAppliedLayoutPhysicalRect)
            switch early {
                case .always: immediate.fulfill()
                case .none: settled.fulfill()
                case .activation: XCTFail("Unlock must not depend on app activation")
            }
        }
        distributed.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
        await fulfillment(of: [immediate], timeout: 2)
        try await workspace.layoutWorkspace()
        let restored = try await left.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, target)

        left.setAxFrame(displaced, target.size)
        await fulfillment(of: [settled], timeout: 3)
        try await workspace.layoutWorkspace()
        let finalLeft = try await left.getAxRect(.nonCancellable)
        let finalRight = try await right.getAxRect(.nonCancellable)
        XCTAssertEqual(finalLeft, target)
        XCTAssertEqual(finalRight, neighbor)
        XCTAssertEqual(workspace.rootTilingContainer.children, [left, right])
    }

    func testNewWindowsDuringLockSupersedePendingReturnsFromTheOlderSnapshot() {
        let root = globalFocus.workspace.rootTilingContainer
        let first = TestWindow.new(id: 1, parent: root)
        let second = TestWindow.new(id: 2, parent: root)
        cacheClosedWindowIfNeeded(disappearing: [first], screenLocked: true)
        first.unbindFromParent()
        XCTAssertTrue(isClosedWindowCached(first.windowId))

        let newcomer = TestWindow.new(id: 3, parent: root)
        cacheClosedWindowIfNeeded(disappearing: [second], screenLocked: true)
        XCTAssertFalse(isClosedWindowCached(first.windowId))
        XCTAssertTrue(isClosedWindowCached(second.windowId))
        XCTAssertFalse(isClosedWindowCached(newcomer.windowId))

        invalidateClosedWindowsCacheIfNeeded(removing: first.windowId)
        XCTAssertTrue(isClosedWindowCached(second.windowId))
        invalidateClosedWindowsCacheIfNeeded(removing: newcomer.windowId)
        XCTAssertFalse(isClosedWindowCached(second.windowId))
    }

    func testDockRestoreRejectsAStaleWorkspaceAndStaysOnItsDisplay() async throws {
        let screens = lifecycleMonitors(2)
        setMonitorInfosForTests(screens)
        let primary = Workspace.get(byName: "primary")
        let home = Workspace.get(byName: "home")
        let current = Workspace.get(byName: "current")
        XCTAssertTrue(screens[0].setVisibleWorkspace(primary))
        XCTAssertTrue(screens[1].setVisibleWorkspace(home))
        XCTAssertTrue(primary.focusWorkspace())
        let panel = TestWindow.new(id: 1, parent: home.floatingWindowsContainer)
        panel.isMacosMinimizedForTest = true
        try await normalizeLayoutReason()
        XCTAssertTrue(panel.parent === macosMinimizedWindowsContainer)

        XCTAssertTrue(screens[1].setVisibleWorkspace(current))
        panel.isMacosMinimizedForTest = false
        XCTAssertNil(confirmedNativeState(.res(.normal), for: panel, in: home))
        try await normalizeLayoutReason()
        XCTAssertTrue(panel.parent === current.floatingWindowsContainer)
        XCTAssertTrue(globalFocus.workspace === primary)
    }

    func testNativeFullscreenReturnsToItsSplitAfterDisplayLossAndReconnect() async throws {
        let screens = lifecycleMonitors(2)
        setMonitorInfosForTests(screens)
        let home = Workspace.get(byName: "home")
        XCTAssertTrue(screens[1].setVisibleWorkspace(home))
        let root = home.rootTilingContainer
        let first = TestWindow.new(id: 1, parent: root, adaptiveWeight: 200)
        let second = TestWindow.new(id: 2, parent: root, adaptiveWeight: 400)
        let third = TestWindow.new(id: 3, parent: root, adaptiveWeight: 300)
        second.isMacosFullscreenForTest = true
        try await normalizeLayoutReason()

        setMonitorInfosForTests([screens[0]])
        XCTAssertEqual(home.workspaceMonitorInfo.rect, screens[0].rect)
        first.setLayoutWeight(.h, 450)
        third.setLayoutWeight(.h, 450)
        setMonitorInfosForTests([])
        setMonitorInfosForTests(screens)
        XCTAssertTrue(screens[1].visibleWorkspace === home)

        second.isMacosFullscreenForTest = false
        try await normalizeLayoutReason()
        XCTAssertEqual(root.children, [first, second, third])
        XCTAssertEqual(root.children.map { $0.getWeight(.h) }, [200, 400, 300])
        XCTAssertFalse(restoreNativeFullscreenPlacement(of: second, in: home))
    }
}
