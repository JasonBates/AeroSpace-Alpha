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

    func testWindowMenuRevealsTheSelectedSiblingOnItsOwnMonitor() async throws {
        let displays = lifecycleMonitors(3)
        setMonitorInfosForTests(displays)
        let left = displays[0].visibleWorkspace
        let middle = displays[1].visibleWorkspace
        let right = displays[2].visibleWorkspace
        let hidden = Workspace.get(byName: "other")
        XCTAssertTrue(displays[1].bindWorkspace(hidden))
        let app = TestApp(pid: 101)
        let visible = TestWindow.new(id: 1, parent: left.rootTilingContainer, app: app)
        let selected = TestWindow.new(id: 2, parent: hidden.rootTilingContainer, app: app)
        let previous = appForTests
        defer { appForTests = previous }
        visible.nativeFocus()
        _ = try await syncFocusFromMacOs(.cancellable, forActivation: true)
        XCTAssertTrue(globalFocus.windowOrNil === visible)
        XCTAssertTrue(displays[1].visibleWorkspace === middle)

        selected.nativeFocus()
        _ = try await syncFocusFromMacOs(.cancellable)
        XCTAssertTrue(globalFocus.windowOrNil === selected)
        XCTAssertTrue(displays[1].visibleWorkspace === hidden)
        XCTAssertTrue(displays[0].visibleWorkspace === left)
        XCTAssertTrue(displays[2].visibleWorkspace === right)
    }

    /// Comet reports a window as focused about 0.13 s after Alpha parks it. Following that report parks the
    /// other window, which then reports itself too, and the two workspaces alternate forever.
    func testParkingAWindowDoesNotMakeItsWorkspacesAlternate() async throws {
        let source = globalFocus.workspace
        let target = Workspace.get(byName: "other")
        let left = TestWindow.new(id: 1, parent: source.rootTilingContainer, rect: parkingFrame)
        let moved = TestWindow.new(id: 2, parent: source.rootTilingContainer, rect: parkingFrame)
        let previous = appForTests
        defer { appForTests = previous }
        moved.nativeFocus()
        _ = try await syncFocusFromMacOs(.cancellable)
        _ = await parseCommand("move-node-to-workspace --focus-follows-window other").cmdOrDie.run(.defaultEnv, .emptyStdin)
        XCTAssertTrue(target.isVisible)

        try await WindowCornerParking().hide(left, in: .bottomRightCorner, on: nil, appId: nil)
        left.nativeFocus() // The app keys the window that was just parked
        _ = try await syncFocusFromMacOs(.cancellable)
        XCTAssertTrue(globalFocus.windowOrNil === moved)
        XCTAssertTrue(target.isVisible)
        // Keystrokes must not go to the parked window
        guard case .res(let focused) = try await getNativeFocusedWindow(.cancellable) else { return XCTFail("Timed out") }
        XCTAssertTrue(focused === moved)
        _ = try await syncFocusFromMacOs(.cancellable)
        XCTAssertTrue(globalFocus.windowOrNil === moved)
    }

    func testWindowMenuStillRevealsAWindowParkedEarlier() async throws {
        let hidden = Workspace.get(byName: "other")
        let visible = TestWindow.new(id: 1, parent: globalFocus.workspace.rootTilingContainer)
        let selected = TestWindow.new(id: 2, parent: hidden.rootTilingContainer, rect: parkingFrame)
        let previous = appForTests
        defer { appForTests = previous }
        try await WindowCornerParking().hide(selected, in: .bottomRightCorner, on: nil, appId: nil)
        selected.parkedAt = .now.addingTimeInterval(-1)
        visible.nativeFocus()
        _ = try await syncFocusFromMacOs(.cancellable)
        selected.nativeFocus()
        _ = try await syncFocusFromMacOs(.cancellable)
        XCTAssertTrue(globalFocus.windowOrNil === selected)
        XCTAssertTrue(hidden.isVisible)
    }

    private let parkingFrame = Rect(topLeftX: 100, topLeftY: 100, width: 400, height: 300)

    func testReactivationCannotRevealAParkedSiblingEvenAfterAnotherRead() async throws {
        let home = globalFocus.workspace
        let hidden = Workspace.get(byName: "other")
        let visible = TestWindow.new(id: 1, parent: home.rootTilingContainer)
        let parked = TestWindow.new(id: 2, parent: hidden.rootTilingContainer)
        let previous = appForTests
        defer { appForTests = previous }
        visible.nativeFocus()
        _ = try await syncFocusFromMacOs(.cancellable)
        parked.nativeFocus()
        _ = try await syncFocusFromMacOs(.cancellable, forActivation: true)
        _ = try await syncFocusFromMacOs(.cancellable)
        XCTAssertTrue(globalFocus.windowOrNil === visible)
        XCTAssertFalse(hidden.isVisible)
    }

    func testAppSwitchBeforeActivationNotificationDoesNotRevealParkedWindow() {
        let home = globalFocus.workspace
        let hidden = Workspace.get(byName: "other")
        let visible = TestWindow.new(id: 1, parent: home.rootTilingContainer)
        let parked = TestWindow.new(id: 2, parent: hidden.rootTilingContainer)
        let otherApp = TestWindow.new(id: 3, parent: home.rootTilingContainer, app: TestApp(pid: 102))
        updateFocusCache(otherApp)
        // Alpha already requested the visible sibling, but macOS activates the parked one.
        XCTAssertTrue(visible.focusWindow())
        updateFocusCache(parked)
        XCTAssertTrue(globalFocus.windowOrNil === visible)
        XCTAssertFalse(hidden.isVisible)
    }

    func testClosingTheFocusedWindowDoesNotRevealItsParkedSibling() {
        let home = globalFocus.workspace
        let hidden = Workspace.get(byName: "other")
        let visible = TestWindow.new(id: 1, parent: home.rootTilingContainer)
        let parked = TestWindow.new(id: 2, parent: hidden.rootTilingContainer)
        updateFocusCache(visible)
        workspaceFocusHold = workspaceFocusHold(forLeaving: visible)
        visible.closeAxWindow()
        updateFocusCache(parked)
        XCTAssertTrue(globalFocus.workspace === home)
        XCTAssertFalse(hidden.isVisible)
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
        XCTAssertEqual(displacedHomes[workspace.name]?.point, displays[0].rect.topLeftCorner)

        setMonitorInfosForTests(displays)
        XCTAssertTrue(globalFocus.windowOrNil === sibling)
        XCTAssertTrue(displays[0].visibleWorkspace === workspace)
        XCTAssertTrue(main.visibleWorkspace === original)
        XCTAssertNil(displacedHomes[workspace.name]?.point)
    }

    func testSelectingHiddenFocusedWorkspaceRepairsVisibility() async {
        let workspace = Workspace.get(byName: "external")
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(window.focusWindow())
        for command in ["workspace external", "workspace --fail-if-noop external", "workspace --auto-back-and-forth external"] {
            // The command refresh can collect the now-empty workspace between iterations.
            let other = Workspace.get(byName: "other")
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
