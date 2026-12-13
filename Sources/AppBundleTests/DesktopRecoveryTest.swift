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
        XCTAssertNil(confirmedNativeState(.succ(.normal), for: panel, in: home))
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
