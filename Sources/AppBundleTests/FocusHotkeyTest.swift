@testable import AppBundle
import Common
import XCTest

@MainActor
final class FocusHotkeyTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    // Replace the queued native desktop scan while we own the session. No
    // simulation should enumerate real apps or move the user's windows.
    private func press(_ binding: String) async throws {
        let commands = parseCommand(binding).cmdOrDie
        try await desktopSessions.runInteractive {
            defer { desktopSessions.schedule(.event) {} }
            try await performHotkey(commands)
        }
        await desktopSessions.active?.value
    }

    func testDirectionalHotkeyHandsOffWithoutReadingUnrelatedFloatingGeometry() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let left = day.open(in: workspace.rootTilingContainer)
        let right = day.open(in: workspace.rootTilingContainer)
        let floating = day.open(in: workspace.floatingWindowsContainer)
        let previous = appForTests
        defer { appForTests = previous }
        XCTAssertTrue(left.focusWindow())
        left.nativeFocus()
        try await workspace.layoutWorkspace()

        var observed = false
        floating.onGetAxRect = { observed = true }
        try await press("focus --ignore-floating right")
        XCTAssertTrue(TestApp.shared.focusedWindow === right)
        XCTAssertFalse(observed)

        // A chained binding might resize or move a tile. It still lays out immediately.
        try await press("focus --ignore-floating left && balance-sizes")
        XCTAssertTrue(TestApp.shared.focusedWindow === left)
        XCTAssertTrue(observed)
    }

    func testFocusShortcutNeedsTwoSettledTilesOnTheSameVisibleWorkspace() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let first = day.open(in: root)
        let second = day.open(in: root)
        func eligible() -> Bool { canFocusBeforeLayout(from: first, to: second) }
        XCTAssertFalse(eligible())
        try await workspace.layoutWorkspace()
        XCTAssertTrue(eligible())
        XCTAssertFalse(canFocusBeforeLayout(from: first, to: first))
        XCTAssertFalse(canFocusBeforeLayout(from: first, to: day.open(in: workspace.floatingWindowsContainer)))
        XCTAssertFalse(canFocusBeforeLayout(from: first, to: day.open(in: Workspace.get(byName: "hidden").rootTilingContainer)))
        root.layout = .accordion
        XCTAssertFalse(eligible())
        root.layout = .tiles
        first.isFullscreen = true
        XCTAssertFalse(eligible())
        first.isFullscreen = false
        second.isHiddenInCornerForTest = true
        XCTAssertFalse(eligible())
        second.isHiddenInCornerForTest = false
        second.isAwaitingOnWindowDetected = true
        XCTAssertFalse(eligible())
        second.isAwaitingOnWindowDetected = false
        XCTAssertTrue(first.focusWindow())
        let started = await FocusMode.shared.start(window: first, workspace: workspace)
        defer { FocusMode.shared.stop() }
        XCTAssertTrue(started)
        XCTAssertFalse(eligible())
    }

    func testOnlyFreshConfirmedKeyboardActivationCanOmitTheEarlyLayout() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let root = globalFocus.workspace.rootTilingContainer
        let first = day.open(in: root, app: TestApp(pid: 101))
        let second = day.open(in: root, app: TestApp(pid: 102))
        let oldHold = workspaceFocusHold
        defer { workspaceFocusHold = oldHold }
        workspaceFocusHold = nil
        XCTAssertTrue(second.focusWindow())
        try await globalFocus.workspace.layoutWorkspace()
        let now = ContinuousClock.now
        let hint = try XCTUnwrap(TileActivation(from: first, to: second, now: now))
        func matches() -> Bool { hint.matches(pid: 102, observed: second, mouseDown: false, now: now) }
        XCTAssertTrue(matches())
        XCTAssertNil(TileActivation(from: first, to: first))
        XCTAssertFalse(hint.matches(pid: nil, observed: second, mouseDown: false, now: now))
        XCTAssertFalse(hint.matches(pid: 101, observed: second, mouseDown: false, now: now))
        XCTAssertFalse(hint.matches(pid: 102, observed: nil, mouseDown: false, now: now))
        XCTAssertFalse(hint.matches(pid: 102, observed: first, mouseDown: false, now: now))
        XCTAssertFalse(hint.matches(pid: 102, observed: second, mouseDown: true, now: now))
        XCTAssertFalse(hint.matches(pid: 102, observed: second, mouseDown: false, now: now.advanced(by: .seconds(1))))
        workspaceFocusHold = WorkspaceFocusHold(workspaceName: globalFocus.workspace.name, since: .now)
        XCTAssertFalse(matches())
        workspaceFocusHold = nil
        second.isFullscreen = true
        XCTAssertFalse(matches())
        second.isFullscreen = false
        let id = second.nativeWindowIdForTest
        second.nativeWindowIdForTest = 8888
        XCTAssertFalse(matches())
        second.nativeWindowIdForTest = id
        XCTAssertTrue(matches())
        second.setAxFrame(.zero, nil)
        XCTAssertFalse(matches())
        let remap = try XCTUnwrap(TileActivation(from: first, to: second, now: now))
        second.invalidateNativeWindowGeometry()
        try await globalFocus.workspace.layoutWorkspace()
        XCTAssertFalse(remap.matches(pid: 102, observed: second, mouseDown: false, now: now))
    }

    func testRepeatedDirectionalFocusRestoresFloatingWindowsAndTheirWeights() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let left = day.open(in: workspace.rootTilingContainer)
        let right = day.open(in: workspace.rootTilingContainer)
        let floating = TestWindow.new(
            id: 42, parent: workspace.floatingWindowsContainer, adaptiveWeight: 7,
            rect: Rect(topLeftX: 60, topLeftY: 60, width: 150, height: 150),
        )
        XCTAssertTrue(left.focusWindow())
        try await workspace.layoutWorkspace()
        let previous = appForTests
        defer { appForTests = previous }
        left.nativeFocus()
        for target in [right, left, right, left] {
            try await press("focus --boundaries all-monitors-outer-frame " + (target === right ? "right" : "left"))
            XCTAssertTrue(globalFocus.windowOrNil === target)
            XCTAssertTrue(TestApp.shared.focusedWindow === target)
            XCTAssertTrue(floating.parent === workspace.floatingWindowsContainer)
            XCTAssertEqual(workspace.rootTilingContainer.children, [left, right])
        }
        XCTAssertEqual(floating.unbindFromParent().adaptiveWeight, 7)
    }
}
