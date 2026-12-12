@testable import AppBundle
import Common
import Testing
import XCTest

@MainActor
final class WorkspaceFocusRecoveryTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        workspaceFocusHold = nil
        updateFocusCache(nil)
    }

    override func tearDown() async throws {
        workspaceFocusHold = nil
        updateFocusCache(nil)
    }

    func testFocusLeavesOtherWindowsAttachedDuringReads() async throws {
        let ws = globalFocus.workspace
        let tile = TestWindow.new(id: 1, parent: ws.rootTilingContainer)
        let first = TestWindow.new(id: 2, parent: ws.floatingWindowsContainer, rect: Rect(topLeftX: 100, topLeftY: 60, width: 400, height: 300))
        let second = TestWindow.new(id: 3, parent: ws.floatingWindowsContainer, rect: Rect(topLeftX: 900, topLeftY: 60, width: 400, height: 300))
        assertTrue(tile.focusWindow())
        try await ws.layoutWorkspace()
        var observed = false
        second.onGetAxRect = {
            observed = true
            XCTAssertTrue(first.parent === ws.floatingWindowsContainer, "First floating window detached while reading second")
            XCTAssertEqual(ws.allLeafWindowsRecursive.count, 3)
        }
        _ = await parseCommand("focus right").cmdOrDie.run(.defaultEnv, .emptyStdin)
        XCTAssertTrue(observed)
        XCTAssertEqual(ws.allLeafWindowsRecursive.count, 3)
    }

    func testFocusedWorkspaceFollowsDisconnectAndReturnsWithItsDisplay() async {
        let displays = lifecycleMonitors(3)
        let main = displays[1]
        setMonitorInfosForTests(displays)
        let original = main.visibleWorkspace
        TestWindow.new(id: 10, parent: original.rootTilingContainer)
        let workspace = Workspace.get(byName: "external")
        XCTAssertTrue(displays[0].setVisibleWorkspace(workspace))
        let window = TestWindow.new(id: 11, parent: workspace.floatingWindowsContainer)
        let sibling = TestWindow.new(id: 12, parent: workspace.rootTilingContainer)
        XCTAssertTrue(window.focusWindow())
        updateFocusCache(window)

        setMonitorInfosForTests([main])
        updateFocusCache(window)
        await refreshModel_nonCancellable()
        XCTAssertTrue(globalFocus.windowOrNil === window)
        XCTAssertTrue(main.visibleWorkspace === workspace)
        XCTAssertTrue(sibling.focusWindow())
        XCTAssertEqual(workspaceNameToHomeMonitorPoint[workspace.name], displays[0].rect.topLeftCorner)

        setMonitorInfosForTests(displays)
        XCTAssertTrue(globalFocus.windowOrNil === sibling)
        XCTAssertTrue(displays[0].visibleWorkspace === workspace)
        XCTAssertTrue(main.visibleWorkspace === original)
        XCTAssertNil(workspaceNameToHomeMonitorPoint[workspace.name])
    }

    func testSelectingHiddenFocusedWorkspaceRepairsVisibility() async {
        let workspace = Workspace.get(byName: "external")
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(window.focusWindow())
        let other = Workspace.get(byName: "other")
        for command in ["workspace external", "workspace --fail-if-noop external", "workspace --auto-back-and-forth external"] {
            XCTAssertTrue(mainMonitorInfo.setVisibleWorkspace(other))
            XCTAssertFalse(workspace.isVisible)
            let result = await parseCommand(command).cmdOrDie.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(result.exitCode.rawValue, 0)
            XCTAssertTrue(globalFocus.windowOrNil === window)
            XCTAssertTrue(workspace.isVisible)
        }
    }

    func testSameNativeFocusReconsideredAfterExpiryOrClick() {
        let displays = lifecycleMonitors(2)
        setMonitorInfosForTests(displays)
        let home = displays[0].visibleWorkspace
        let remote = Workspace.get(byName: "external")
        XCTAssertTrue(displays[1].setVisibleWorkspace(remote))
        let window = TestWindow.new(id: 1, parent: remote.floatingWindowsContainer)
        for click in [false, true] {
            XCTAssertTrue(home.focusWorkspace())
            workspaceFocusHold = WorkspaceFocusHold(workspaceName: home.name, since: .now)
            updateFocusCache(window)
            updateFocusCache(window)
            XCTAssertTrue(globalFocus.workspace === home)
            workspaceFocusHold = click ? nil : WorkspaceFocusHold(workspaceName: home.name, since: .now.addingTimeInterval(-2))
            updateFocusCache(window)
            XCTAssertTrue(globalFocus.windowOrNil === window)
            XCTAssertNil(workspaceFocusHold)
        }
    }
}
