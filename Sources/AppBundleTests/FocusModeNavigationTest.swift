@testable import AppBundle
import Common
import XCTest

@MainActor
final class FocusModeNavigationTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    private let focus = "focus --boundaries all-monitors-outer-frame "

    func testVisitEveryTileAcrossThreeMonitorsAndReturnWithoutMovingItsHome() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(3))
        let spaces = ["left", "middle", "right"].map { Workspace.get(byName: $0) }
        var tiles: [TestWindow] = []
        for (index, workspace) in spaces.enumerated() {
            XCTAssertTrue(day.monitors[index].setVisibleWorkspace(workspace))
            tiles.append(day.open(in: workspace.rootTilingContainer))
            tiles.append(day.open(in: workspace.rootTilingContainer))
        }
        try await day.command("focus --window-id \(tiles[2].windowId)")
        let original = try await day.frames(tiles)
        try await day.command("focus-mode")
        var previous = 2
        for next in [1, 0, 0, 1, 2, 3, 4, 5, 5, 4, 3, 2] {
            let side = next == previous ? (next == 0 ? "left" : "right") : (next < previous ? "left" : "right")
            try await day.command(focus + side)
            let window = tiles[next]
            XCTAssertTrue(globalFocus.windowOrNil === window, day.context)
            XCTAssertEqual(FocusMode.shared.windowId, window.windowId, day.context)
            XCTAssertTrue(window.nodeWorkspace === spaces[next / 2], day.context)
            let frames = try await day.frames(tiles)
            XCTAssertEqual(frames[next].center.x, day.monitors[1].rect.center.x, accuracy: 0.01, day.context)
            for i in tiles.indices where i != next { XCTAssertEqual(frames[i], original[i], day.context) }
            previous = next
        }
        try await day.command("focus-mode")
        XCTAssertFalse(FocusMode.shared.isActive)
        try await day.assertFrames(tiles, equalTo: original)
    }

    func testCrossingToFloatingWindowUsesMainDisplayAndRestoresOnReturn() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let home = Workspace.get(byName: "home")
        let side = Workspace.get(byName: "side")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(home))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(side))
        let editor = day.open(in: home.rootTilingContainer)
        let panel = day.open(in: side.floatingWindowsContainer)
        let saved = Rect(topLeftX: 2330, topLeftY: 118, width: 610, height: 402)
        panel.setAxFrame(saved.topLeftCorner, saved.size)
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command("focus-mode")
        try await day.command(focus + "right")
        XCTAssertEqual(FocusMode.shared.windowId, panel.windowId)
        let showing = try await day.frames([panel])
        XCTAssertEqual(showing[0].center.x, day.monitors[0].rect.center.x, accuracy: 0.01)
        try await day.command(focus + "left")
        XCTAssertEqual(FocusMode.shared.windowId, editor.windowId)
        XCTAssertTrue(panel.nodeWorkspace === side)
        try await day.assertFrames([panel], equalTo: [saved])
        try await day.command("workspace side")
        XCTAssertFalse(FocusMode.shared.isActive)
    }

    func testEmptyDisplayExitsAndStaleFloatingReadCannotTakeOver() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let home = Workspace.get(byName: "home")
        let side = Workspace.get(byName: "side")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(home))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(side))
        let editor = day.open(in: home.rootTilingContainer)
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command("focus-mode")
        try await day.command(focus + "right")
        XCTAssertTrue(globalFocus.workspace === side)
        XCTAssertFalse(FocusMode.shared.isActive)

        let panel = day.open(in: side.floatingWindowsContainer)
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command("focus-mode")
        panel.onGetAxRect = { FocusMode.shared.stop() }
        try await day.command(focus + "right")
        XCTAssertFalse(FocusMode.shared.isActive)
        XCTAssertTrue(panel.nodeWorkspace === side)
    }

    func testPinnedModeAndUnrelatedFocusChangesStillExitAtTheBoundary() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let home = Workspace.get(byName: "home")
        let side = Workspace.get(byName: "side")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(home))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(side))
        let editor = day.open(in: home.rootTilingContainer)
        let first = day.open(in: side.rootTilingContainer)
        let last = day.open(in: side.rootTilingContainer)
        try await day.command("focus --window-id \(last.windowId)")
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command("focus-mode --stay-on-monitor")
        try await day.command(focus + "right")
        XCTAssertTrue(globalFocus.windowOrNil === last)
        XCTAssertFalse(FocusMode.shared.isActive)
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command("focus-mode")
        try await day.command("focus --window-id \(first.windowId)")
        XCTAssertFalse(FocusMode.shared.isActive)
    }

    func testOrdinaryFocusUsesLastWindowButFocusedWrapEntersAtTheNearEdge() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let left = Workspace.get(byName: "left")
        let right = Workspace.get(byName: "right")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(left))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(right))
        let first = day.open(in: left.rootTilingContainer)
        let last = day.open(in: left.rootTilingContainer)
        let editor = day.open(in: right.rootTilingContainer)
        try await day.command("focus --window-id \(first.windowId)")
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command(focus + "left")
        XCTAssertTrue(globalFocus.windowOrNil === first)
        try await day.command("focus --window-id \(last.windowId)")
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command("focus-mode")
        try await day.command(focus + "--boundaries-action fail right", expecting: 2)
        XCTAssertEqual(FocusMode.shared.windowId, editor.windowId)
        try await day.command(focus + "--boundaries-action wrap-around-all-monitors right")
        XCTAssertTrue(globalFocus.windowOrNil === first)
        XCTAssertEqual(FocusMode.shared.windowId, first.windowId)
    }

    func testVerticalCrossingExitsFocusMode() async throws {
        let lower = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 2, name: "Lower",
            rect: Rect(topLeftX: 0, topLeftY: 1080, width: 1920, height: 1080), isMain: false,
        )
        let day = LifecycleScenario(monitors: lifecycleMonitors(1) + [lower])
        let top = Workspace.get(byName: "top")
        let bottom = Workspace.get(byName: "bottom")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(top))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(bottom))
        let source = day.open(in: top.rootTilingContainer)
        let destination = day.open(in: bottom.rootTilingContainer)
        try await day.command("focus --window-id \(source.windowId)")
        try await day.command("focus-mode")
        try await day.command(focus + "down")
        XCTAssertTrue(globalFocus.windowOrNil === destination)
        XCTAssertFalse(FocusMode.shared.isActive)
    }

    func testExplicitFullscreenEndsFocusModeOnlyWhenEntering() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let tile = day.open(in: globalFocus.workspace.rootTilingContainer)
        try await day.command("focus --window-id \(tile.windowId)")
        try await day.command("focus-mode")
        try await day.command("fullscreen --fail-if-noop off", expecting: 2)
        XCTAssertTrue(FocusMode.shared.isActive)
        try await day.command("fullscreen --no-outer-gaps on")
        XCTAssertFalse(FocusMode.shared.isActive)
        XCTAssertTrue(tile.isFullscreen)
        XCTAssertTrue(tile.noOuterGapsInFullscreen)
    }
}
