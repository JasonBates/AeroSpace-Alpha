@testable import AppBundle
import Common
import Testing
import XCTest

@MainActor
final class MonitorTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testStaleMonitorFallsBackToClosestLiveMonitor() {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([left, right])
        let workspace = Workspace.get(byName: "right")
        assertTrue(right.setVisibleWorkspace(workspace))

        setMonitorInfosForTests([left]) // The right monitor is unplugged; `right` is now a stale snapshot

        // Used to recurse until the stack guard was hit (issue #506)
        assertTrue(right.toMonitorOrRearrangeMonitors() === left.toMonitorOrRearrangeMonitors())
        assertEquals(right.visibleWorkspace, left.visibleWorkspace)
        assertEquals(workspace.workspaceMonitorInfo.rect, left.rect) // Moved to the remaining monitor
    }

    func testEmptyScreenListKeepsKnownMonitors() {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([left, right])
        let workspace = Workspace.get(byName: "right")
        assertTrue(right.setVisibleWorkspace(workspace))

        setMonitorInfosForTests([]) // Every display momentarily off during reconfiguration

        assertEquals(Monitor.all.count, 2)
        assertEquals(right.visibleWorkspace, workspace)
        _ = Point(x: 100, y: 100).monitorApproximation // Used to die on the empty list
    }

    func testGeometryChangeAtSameCornerRefreshesMonitorInfo() {
        let before = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([before])
        assertEquals(before.toMonitorOrRearrangeMonitors().info.visibleRect, before.visibleRect)

        // The Dock appears: same corner and size, smaller visible rect. macOS reports it without a monitor change
        let after = testMonitor(1, before.rect, visibleRect: Rect(topLeftX: 0, topLeftY: 25, width: 1920, height: 980))
        monitorInfosForTests = [after]
        gcMonitors()

        assertEquals(after.toMonitorOrRearrangeMonitors().info.visibleRect, after.visibleRect)
        assertEquals(Workspace.get(byName: name).workspaceMonitorInfo.visibleRect, after.visibleRect)
    }

    func testWorkspacesReturnWhenTheirMonitorReconnects() {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([left, right])
        let shown = Workspace.get(byName: "shown")
        let hidden = Workspace.get(byName: "hidden")
        TestWindow.new(id: 1, parent: shown.rootTilingContainer)
        TestWindow.new(id: 2, parent: hidden.rootTilingContainer)
        assertTrue(right.setVisibleWorkspace(hidden))
        assertTrue(right.setVisibleWorkspace(shown))
        let leftVisible = left.visibleWorkspace

        setMonitorInfosForTests([left]) // Unplugged, or asleep
        assertEquals(shown.workspaceMonitorInfo.rect, left.rect)
        assertEquals(hidden.workspaceMonitorInfo.rect, left.rect)

        setMonitorInfosForTests([left, right]) // Back
        assertEquals(shown.workspaceMonitorInfo.rect, right.rect)
        assertEquals(hidden.workspaceMonitorInfo.rect, right.rect)
        assertEquals(right.visibleWorkspace, shown)
        assertEquals(left.visibleWorkspace, leftVisible)
    }

    func testReconnectRestoresPinnedWorkspaceCoveredByFocusedDisplay() {
        let monitors = lifecycleMonitors(3)
        let (left, centre, right) = (monitors[0], monitors[1], monitors[2])
        setMonitorInfosForTests(monitors)
        config.workspaceToMonitorForceAssignment = [
            "2": [.sequenceNumber(1)], "4": [.sequenceNumber(2)], "5": [.sequenceNumber(2)], "8": [.sequenceNumber(3)],
        ]
        let work = Workspace.get(byName: "5")
        let other = Workspace.get(byName: "4")
        let planning = Workspace.get(byName: "8")
        let editor = TestWindow.new(id: 1, parent: work.rootTilingContainer)
        let planner = TestWindow.new(id: 2, parent: planning.rootTilingContainer)
        assertTrue(left.setVisibleWorkspace(Workspace.get(byName: "2")))
        assertTrue(editor.focusWindow())
        assertTrue(planner.focusWindow())

        setMonitorInfosForTests([left, centre])
        assertTrue(centre.visibleWorkspace === planning)
        // A refresh can rebind another pinned workspace last without making it visible.
        assertTrue(centre.bindWorkspace(other))
        setMonitorInfosForTests([left, centre, right])

        assertTrue(centre.visibleWorkspace === work)
        assertTrue(right.visibleWorkspace === planning)
        assertTrue(globalFocus.windowOrNil === planner)
        assertEquals(left.visibleWorkspace.name, "2")
    }

    func testUserSwitchOnFallbackDisplaySurvivesReconnect() {
        let monitors = lifecycleMonitors(2)
        setMonitorInfosForTests(monitors)
        config.workspaceToMonitorForceAssignment = ["work": [.main], "other": [.main], "planning": [.secondary]]
        let work = Workspace.get(byName: "work")
        let other = Workspace.get(byName: "other")
        let planning = Workspace.get(byName: "planning")
        assertTrue(TestWindow.new(id: 1, parent: work.rootTilingContainer).focusWindow())
        assertTrue(TestWindow.new(id: 2, parent: planning.rootTilingContainer).focusWindow())

        setMonitorInfosForTests([monitors[0]])
        assertTrue(monitors[0].visibleWorkspace === planning)
        assertTrue(other.focusWorkspace())
        setMonitorInfosForTests(monitors)

        assertTrue(monitors[0].visibleWorkspace === other)
        assertTrue(monitors[1].visibleWorkspace === planning)
        assertTrue(globalFocus.workspace === other)
    }

    func testDisplacedWorkspacesFollowDisplayIdentityOnly() {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080), uuid: "left")
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080), uuid: "right")
        let replacement = testMonitor(2, right.rect, uuid: "replacement")
        let shifted = testMonitor(3, Rect(topLeftX: 3840, topLeftY: 40, width: 1920, height: 1080), uuid: "right")
        setMonitorInfosForTests([left, right])
        let shown = Workspace.get(byName: "shown")
        let hidden = Workspace.get(byName: "hidden")
        let moved = Workspace.get(byName: "moved")
        for (index, workspace) in [hidden, moved, shown].enumerated() {
            TestWindow.new(id: OpaqueWindowId(UInt64(index + 1)), parent: workspace.rootTilingContainer)
            assertTrue(right.setVisibleWorkspace(workspace))
        }

        setMonitorInfosForTests([left])
        assertTrue(left.setVisibleWorkspace(moved))
        setMonitorInfosForTests([left, replacement])
        assertEquals(shown.workspaceMonitorInfo.rect, left.rect)
        assertEquals(hidden.workspaceMonitorInfo.rect, left.rect)
        setMonitorInfosForTests([left, replacement, shifted])
        assertEquals(shifted.visibleWorkspace, shown)
        assertEquals(hidden.workspaceMonitorInfo.rect, shifted.rect)
        assertEquals(left.visibleWorkspace, moved)
    }

    func testSurvivingMonitorKeepsItsWorkspacesWhenItBecomesMain() {
        let primary = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080), uuid: "primary")
        let secondary = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080), uuid: "secondary")
        let remaining = testMonitor(1, primary.rect, uuid: "secondary")
        let returned = testMonitor(2, Rect(topLeftX: -1920, topLeftY: 40, width: 1920, height: 1080), uuid: "primary")
        setMonitorInfosForTests([primary, secondary])
        let first = Workspace.get(byName: "first")
        let second = Workspace.get(byName: "second")
        TestWindow.new(id: 1, parent: first.rootTilingContainer)
        TestWindow.new(id: 2, parent: second.rootTilingContainer)
        assertTrue(primary.setVisibleWorkspace(first))
        assertTrue(secondary.setVisibleWorkspace(second))
        assertTrue(second.focusWorkspace())

        setMonitorInfosForTests([remaining])
        assertEquals(remaining.visibleWorkspace, second)
        setMonitorInfosForTests([remaining, returned])
        assertEquals(returned.visibleWorkspace, first)
        assertEquals(remaining.visibleWorkspace, second)
    }

    func testOneStepReplacementDoesNotInheritTheOriginalMonitor() {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080), uuid: "left")
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080), uuid: "right")
        let replacement = testMonitor(2, right.rect, uuid: "replacement")
        setMonitorInfosForTests([left, right])
        let workspace = Workspace.get(byName: "shown")
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertTrue(right.setVisibleWorkspace(workspace))

        setMonitorInfosForTests([left, replacement])
        assertEquals(workspace.workspaceMonitorInfo.rect, left.rect)
        setMonitorInfosForTests([left, right])
        assertEquals(right.visibleWorkspace, workspace)
    }

    func testRestartWhileDisconnectedRemembersShiftedDisplay() async throws {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080), uuid: "left")
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080), uuid: "right")
        let shifted = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 40, width: 1920, height: 1080), uuid: "right")
        setMonitorInfosForTests([left, right])
        let workspace = Workspace.get(byName: "shown")
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.nativeWindowIdForTest = 123
        assertTrue(right.setVisibleWorkspace(workspace))
        let connected = capturePersistedLayout()
        setMonitorInfosForTests([left])
        let data = try JSONEncoder().encode(capturePersistedLayout())
        forgetDisplacedWorkspacesForTests()
        try await applyPersistedLayout(JSONDecoder().decode(PersistedLayout.self, from: data), to: [window])
        setMonitorInfosForTests([left, shifted])
        assertEquals(shifted.visibleWorkspace, workspace)

        assertTrue(left.setVisibleWorkspace(workspace))
        try await applyPersistedLayout(connected, to: [window])
        assertEquals(shifted.visibleWorkspace, workspace)
    }

    func testWorkspaceShownElsewhereMeanwhileStaysThere() {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([left, right])
        let workspace = Workspace.get(byName: "moved")
        TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertTrue(right.setVisibleWorkspace(workspace))

        setMonitorInfosForTests([left])
        assertTrue(left.setVisibleWorkspace(workspace)) // The user switches to it while the monitor is gone
        setMonitorInfosForTests([left, right])

        assertEquals(workspace.workspaceMonitorInfo.rect, left.rect)
        assertEquals(left.visibleWorkspace, workspace)
        assertTrue(right.visibleWorkspace != workspace)
    }

    func testRecreatedWorkspaceDoesNotFollowItsCollectedNamesake() {
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([left, right])
        assertTrue(right.setVisibleWorkspace(Workspace.get(byName: "w")))
        assertTrue(right.setVisibleWorkspace(Workspace.get(byName: "other")))

        setMonitorInfosForTests([left]) // "w" now remembers the right monitor as its home
        Workspace.garbageCollectUnusedWorkspaces() // "w" is empty and invisible
        let recreated = Workspace.get(byName: "w")
        TestWindow.new(id: 1, parent: recreated.rootTilingContainer)
        setMonitorInfosForTests([left, right])

        assertEquals(recreated.workspaceMonitorInfo.rect, left.rect)
    }

    func testClamshellDayKeepsEveryWorkspace() {
        // Lid closed at work: the external monitor is the only screen
        let work = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 3840, height: 2160))
        setMonitorInfosForTests([work])
        let mail = Workspace.get(byName: "mail")
        let code = Workspace.get(byName: "code")
        TestWindow.new(id: 1, parent: mail.rootTilingContainer)
        TestWindow.new(id: 2, parent: code.rootTilingContainer)
        TestWindow.new(id: 3, parent: code.rootTilingContainer)
        assertTrue(work.setVisibleWorkspace(mail))
        assertTrue(work.setVisibleWorkspace(code))

        setMonitorInfosForTests([]) // Unplugged with the lid closed: no screen at all, the Mac sleeps

        let builtIn = testMonitor(2, Rect(topLeftX: 0, topLeftY: 0, width: 1512, height: 982))
        setMonitorInfosForTests([builtIn]) // At home with the lid open
        assertEquals(mail.workspaceMonitorInfo.rect, builtIn.rect)
        assertEquals(code.workspaceMonitorInfo.rect, builtIn.rect)
        assertTrue(builtIn.setVisibleWorkspace(mail))

        setMonitorInfosForTests([work]) // Back at work, lid closed, monitor plugged in
        assertEquals(Monitor.all.count, 1)
        assertEquals(mail.workspaceMonitorInfo.rect, work.rect)
        assertEquals(code.workspaceMonitorInfo.rect, work.rect)
        assertEquals(code.rootTilingContainer.children.count, 2)
        assertEquals(work.visibleWorkspace, mail) // Whatever was last shown at home
    }

    func testWindowMacosMovedWhileTheDisplayBlinkedIsTiledAgain() async throws {
        let screen = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([screen])
        let workspace = screen.visibleWorkspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        let tiled = try await window.getAxRect(.nonCancellable).orDie()

        // The display goes off and on again, and macOS moves the window meanwhile
        setMonitorInfosForTests([])
        window.setAxFrame(Point(x: 100, y: 100), CGSize(width: 800, height: 600))
        setMonitorInfosForTests([screen])

        // Its tile comes out the same as before, which used to skip the write and leave it where macOS put it
        try await workspace.layoutWorkspace()
        assertEquals(try await window.getAxRect(.nonCancellable), tiled)
    }

    func testUnminimizeAfterItsWorkspaceWasCollectedReturnsToItsMonitor() async throws {
        config.automaticallyUnhideMacosHiddenApps = true
        let left = testMonitor(1, Rect(topLeftX: 0, topLeftY: 0, width: 1920, height: 1080))
        let right = testMonitor(2, Rect(topLeftX: 1920, topLeftY: 0, width: 1920, height: 1080))
        setMonitorInfosForTests([left, right])
        let leftWorkspace = Workspace.get(byName: "left")
        TestWindow.new(id: 1, parent: leftWorkspace.rootTilingContainer)
        assertTrue(left.setVisibleWorkspace(leftWorkspace))
        let scratch = Workspace.get(byName: "scratch")
        let window = TestWindow.new(id: 2, parent: scratch.rootTilingContainer)
        assertTrue(right.setVisibleWorkspace(scratch))

        window.isMacosMinimizedForTest = true
        try await normalizeLayoutReason() // The last window of "scratch" goes to the Dock
        assertTrue(right.setVisibleWorkspace(Workspace.get(byName: "other")))
        assertTrue(leftWorkspace.focusWorkspace()) // Focus is on the other monitor at the Dock click
        Workspace.garbageCollectUnusedWorkspaces()
        assertTrue(Workspace.all.allSatisfy { $0.name != "scratch" })

        window.isMacosMinimizedForTest = false
        try await normalizeLayoutReason()

        assertEquals(window.nodeWorkspace?.name, "other")
    }

    func testGarbageCollectedWorkspaceLeavesTheTree() {
        let workspace = Workspace.get(byName: "collected")
        let container = workspace.parent
        assertTrue(container != nil)

        Workspace.garbageCollectUnusedWorkspaces() // Empty, invisible and unfocused

        assertTrue(workspace.parent == nil)
        assertTrue(container?.children.contains(where: { $0 === workspace }) == false)
        assertTrue(Workspace.get(byName: "collected") !== workspace)
    }
}

private struct MonitorTestMonitorInfo: MonitorInfo {
    let monitorAppKitNsScreenScreensId: Int
    let name: String
    let rect: Rect
    let visibleRect: Rect
    let isMain: Bool
    let displayUUID: String?
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
}

private func testMonitor(_ id: Int, _ rect: Rect, visibleRect: Rect? = nil, uuid: String? = nil) -> MonitorInfo {
    MonitorTestMonitorInfo(
        monitorAppKitNsScreenScreensId: id,
        name: uuid == nil ? "Test Monitor \(id)" : "Identical model",
        rect: rect,
        visibleRect: visibleRect ?? rect,
        isMain: rect.topLeftX == 0 && rect.topLeftY == 0,
        displayUUID: uuid,
    )
}
