@testable import AppBundle
import Common
import XCTest

@MainActor
final class FullscreenMoveTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.enableNormalizationFlattenContainers = true
        config.enableNormalizationOppositeOrientationForNestedContainers = true
    }

    private let move = "move --tile-before-monitor --boundaries all-monitors-outer-frame "

    func testFullscreenVisitsEitherSideAndReturnsWithoutChangingThePair() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(3))
        let spaces = ["left", "middle", "right"].map { Workspace.get(byName: $0) }
        for (index, workspace) in spaces.enumerated() {
            XCTAssertTrue(day.monitors[index].setVisibleWorkspace(workspace))
        }
        let visitor = day.open(in: spaces[1].rootTilingContainer)
        let left = [day.open(in: spaces[0].rootTilingContainer), day.open(in: spaces[0].rootTilingContainer)]
        let right = [day.open(in: spaces[2].rootTilingContainer), day.open(in: spaces[2].rootTilingContainer)]
        try await day.command("focus --window-id \(left[0].windowId)")
        try await day.command("resize width +100")
        let original = try await day.frames(left + right + [visitor])
        for (side, destination, pair, other) in [("left", spaces[0], left, right), ("right", spaces[2], right, left)] {
            for resident in [other[0], pair[0]] {
                try await day.command("fullscreen on --window-id \(resident.windowId)")
            }
            try await day.command("focus --window-id \(visitor.windowId)")
            try await day.command("fullscreen on")
            try await day.command(move + side)
            XCTAssertTrue(visitor.nodeWorkspace === destination)
            XCTAssertTrue(globalFocus.windowOrNil === visitor)
            XCTAssertFalse(visitor.isFullscreen)
            XCTAssertFalse(pair[0].isFullscreen)
            XCTAssertTrue(other[0].isFullscreen)
            let frames = try await day.frames(pair + [visitor])
            XCTAssertEqual(Set(frames.map { $0.minX }).count, 3)
            XCTAssertTrue(frames.allSatisfy { $0.width < destination.workspaceMonitorInfo.visibleRect.width })
            try await day.command(move + (side == "left" ? "right" : "left"))
            XCTAssertTrue(visitor.nodeWorkspace === spaces[1])
            XCTAssertFalse(pair[0].isFullscreen)
            try await day.command("fullscreen off --window-id \(other[0].windowId)")
            try await day.step("normalize the returning layout") {
                for workspace in spaces { workspace.normalizeContainers() }
            }
            try await day.assertFrames(left + right + [visitor], equalTo: original)
        }
    }

    func testLocalMoveExitsFullscreenButRejectedMoveDoesNot() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let root = globalFocus.workspace.rootTilingContainer
        let moving = day.open(in: root)
        let other = day.open(in: root)
        try await day.command("focus --window-id \(moving.windowId)")
        try await day.command("fullscreen on")
        try await day.command("move --fail-if-fullscreen right", expecting: 2)
        try await day.command("move --boundaries-action fail left", expecting: 2)
        XCTAssertTrue(moving.isFullscreen)
        try await day.command(move + "right")
        XCTAssertFalse(moving.isFullscreen)
        let frames = try await day.frames([moving, other])
        XCTAssertGreaterThan(frames[0].minX, frames[1].minX)
        try await day.command("fullscreen on")
        try await day.command("move up")
        XCTAssertTrue(moving.isFullscreen)
    }

    func testFloatingArrivalRevealsTilesOnlyAfterCrossing() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let first = Workspace.get(byName: "first")
        let second = Workspace.get(byName: "second")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(first))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(second))
        let resident = day.open(in: second.rootTilingContainer)
        _ = day.open(in: second.rootTilingContainer)
        let panel = day.open(in: first.floatingWindowsContainer)
        try await day.command("fullscreen on --window-id \(resident.windowId)")
        try await day.command("focus --window-id \(panel.windowId)")
        try await day.command(move + "--floating-pixels 20 right")
        XCTAssertTrue(resident.isFullscreen)
        try await day.command(move + "--floating-pixels 1920 right")
        XCTAssertTrue(panel.nodeWorkspace === second)
        XCTAssertFalse(resident.isFullscreen)
        XCTAssertTrue(panel.isFloating)
    }

    func testDirectMonitorMoveClearsBothFullscreenTilesButFailedMoveLeavesThemAlone() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let left = Workspace.get(byName: "left")
        let right = Workspace.get(byName: "right")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(left))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(right))
        let visitor = day.open(in: left.rootTilingContainer)
        let resident = day.open(in: right.rootTilingContainer)
        try await day.command("fullscreen on --window-id \(resident.windowId)")
        try await day.command("focus --window-id \(visitor.windowId)")
        try await day.command("fullscreen on")
        try await day.command("move-node-to-monitor --focus-follows-window left", expecting: 2)
        XCTAssertTrue(visitor.isFullscreen)
        XCTAssertTrue(resident.isFullscreen)
        try await day.command("move-node-to-monitor --focus-follows-window right")
        XCTAssertTrue(visitor.nodeWorkspace === right)
        XCTAssertFalse(visitor.isFullscreen)
        XCTAssertFalse(resident.isFullscreen)
    }

    func testHorizontalStopAndWrapToSameMonitorRevealOnlyOnSuccess() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let home = globalFocus.workspace
        let tile = day.open(in: home.rootTilingContainer)
        try await day.command("focus --window-id \(tile.windowId)")
        for side in ["left", "right"] {
            try await day.command("fullscreen on")
            try await day.command("move --boundaries-action fail " + side, expecting: 2)
            XCTAssertTrue(tile.isFullscreen)
            try await day.command("move --boundaries-action stop " + side)
            XCTAssertFalse(tile.isFullscreen)
            try await day.command("fullscreen on")
            try await day.command("move-node-to-monitor " + side, expecting: 2)
            XCTAssertTrue(tile.isFullscreen)
            try await day.command("move-node-to-monitor --wrap-around " + side)
            XCTAssertFalse(tile.isFullscreen)
            XCTAssertTrue(tile.nodeWorkspace === home)
        }
    }

    func testOnlyDirectionalHorizontalAttemptsExitFullscreen() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let tile = day.open(in: globalFocus.workspace.rootTilingContainer)
        try await day.command("focus --window-id \(tile.windowId)")
        try await day.command("fullscreen on")
        for command in ["move --boundaries-action stop down", "move-node-to-monitor --wrap-around up", "move-node-to-monitor main"] {
            try await day.command(command)
            XCTAssertTrue(tile.isFullscreen, command)
        }
        tile.isMacosFullscreenForTest = true
        try await day.command("move --fail-if-macos-native-fullscreen right", expecting: 2)
        XCTAssertTrue(tile.isFullscreen)
        try await day.command("move --boundaries-action stop right")
        XCTAssertFalse(tile.isFullscreen)
        XCTAssertTrue(tile.isMacosFullscreenForTest)
    }

    func testWorkspaceArrivalOnlyRevealsTheVisibleDestination() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let home = Workspace.get(byName: "home")
        let side = Workspace.get(byName: "side")
        let hidden = Workspace.get(byName: "hidden")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(home))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(side))
        let visitor = day.open(in: home.floatingWindowsContainer)
        let tile = day.open(in: side.rootTilingContainer)
        let parked = day.open(in: hidden.rootTilingContainer)
        try await day.command("focus --window-id \(visitor.windowId)")
        try await day.command("fullscreen on --window-id \(tile.windowId)")
        try await day.command("fullscreen on --window-id \(parked.windowId)")
        try await day.command("move-node-to-workspace --fail-if-noop --window-id \(tile.windowId) side", expecting: 2)
        XCTAssertTrue(tile.isFullscreen)
        try await day.command("move-node-to-workspace hidden")
        XCTAssertTrue(parked.isFullscreen)
        XCTAssertTrue(tile.isFullscreen)
        try await day.command("move-node-to-workspace --window-id \(visitor.windowId) side")
        XCTAssertTrue(visitor.nodeWorkspace === side)
        XCTAssertFalse(tile.isFullscreen)
        XCTAssertTrue(parked.isFullscreen)
    }
}
