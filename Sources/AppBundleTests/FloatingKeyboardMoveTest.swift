@testable import AppBundle
import AppKit
import Common
import XCTest

@MainActor
final class FloatingKeyboardMoveTest: XCTestCase {
    private let move = "move --tile-before-monitor --boundaries all-monitors-outer-frame"

    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.automaticallyUnhideMacosHiddenApps = true
        workspaceFocusHold = nil
    }

    func testRepeatedKeyboardMovesAfterFloatingATileSurviveLayout() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let left = Workspace.get(byName: "left")
        let right = Workspace.get(byName: "right")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(left))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(right))
        let window = day.open(in: left.rootTilingContainer)
        try await day.command("focus --window-id \(window.windowId)")
        window.lastFloatingSize = CGSize(width: 600, height: 400)
        try await day.command("layout floating")
        try await day.command("center")
        for _ in 0 ..< 4 { try await day.command("\(move) right") }
        XCTAssertTrue(window.parent === left.floatingWindowsContainer, day.context)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1428, topLeftY: 340, width: 600, height: 400)])

        try await day.command("\(move) right")
        try await day.step("settle after crossing the monitor boundary") {}
        XCTAssertTrue(window.parent === right.floatingWindowsContainer, day.context)
        XCTAssertTrue(globalFocus.windowOrNil === window, day.context)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1920, topLeftY: 340, width: 600, height: 400)])

        for _ in 0 ..< 2 { try await day.command("\(move) left") }
        XCTAssertTrue(window.parent === left.floatingWindowsContainer, day.context)
        XCTAssertTrue(globalFocus.windowOrNil === window, day.context)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1320, topLeftY: 340, width: 600, height: 400)])
    }

    private func floatingPair(_ monitors: [MonitorInfo] = lifecycleMonitors(2)) -> (LifecycleScenario, Workspace, Workspace, TestWindow) {
        let day = LifecycleScenario(monitors: monitors)
        let first = Workspace.get(byName: "first")
        let second = Workspace.get(byName: "second")
        XCTAssertTrue(monitors[0].setVisibleWorkspace(first))
        XCTAssertTrue(monitors[1].setVisibleWorkspace(second))
        let window = day.open(in: first.floatingWindowsContainer)
        XCTAssertTrue(window.focusWindow())
        return (day, first, second, window)
    }

    func testReversingPartialCrossingAndMovingAcrossOtherAxisAreExactNudges() async throws {
        let (day, first, _, window) = floatingPair()
        window.setAxFrame(Point(x: 1500, y: 100), nil)
        try await day.command("\(move) --floating-pixels 10 right")
        try await day.command("\(move) --floating-pixels 5 down")
        try await day.command("\(move) --floating-pixels 2 left")
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1508, topLeftY: 105, width: 600, height: 400)])

        window.setAxFrame(Point(x: 80, y: -10), CGSize(width: 2000, height: 1200))
        try await day.command("move --floating-pixels 6 left")
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 74, topLeftY: -10, width: 2000, height: 1200)])
    }

    func testWorkspaceAndOuterBoundariesStopOrFailWithoutMovingOffscreen() async throws {
        let (day, first, second, window) = floatingPair()
        window.setAxFrame(Point(x: 1300, y: 100), nil)
        try await day.command("move --boundaries workspace --boundaries-action fail right", expecting: 2)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1300, topLeftY: 100, width: 600, height: 400)])
        try await day.command("move right")
        try await day.command("move --boundaries workspace --boundaries-action stop right")
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1320, topLeftY: 100, width: 600, height: 400)])
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)

        try await day.command("\(move) --floating-pixels 3000 right")
        try await day.command("\(move) --boundaries-action fail right", expecting: 2)
        try await day.command("\(move) right")
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 3240, topLeftY: 100, width: 600, height: 400)])
        XCTAssertTrue(window.parent === second.floatingWindowsContainer)
        try await day.command("\(move) --boundaries-action wrap-around-all-monitors --floating-pixels 301 right")
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 0, topLeftY: 100, width: 600, height: 400)])
    }

    func testShortExplicitCrossingOfBackgroundWindowKeepsFocus() async throws {
        let (day, first, second, window) = floatingPair()
        let editor = day.open(in: first.rootTilingContainer)
        try await day.command("focus --window-id \(editor.windowId)")
        window.setAxFrame(Point(x: 1619, y: 100), nil)
        let command = "\(move) --window-id \(window.windowId) --floating-pixels"
        try await day.command("\(command) 0 right")
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)
        try await day.command("\(command) 1 right")
        XCTAssertTrue(window.parent === second.floatingWindowsContainer)
        XCTAssertTrue(globalFocus.windowOrNil === editor)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1920, topLeftY: 100, width: 600, height: 400)])
    }

    func testFractionalNudgeUsesSameMonitorAsLayout() async throws {
        let (day, _, second, window) = floatingPair()
        window.setAxFrame(Point(x: 1618.75, y: 100), nil)
        try await day.command("\(move) --floating-pixels 1 right")
        XCTAssertTrue(window.parent === second.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1920, topLeftY: 100, width: 600, height: 400)])
    }

    func testOffsetVerticalPairWithMenuBarAndPinnedTitleBar() async throws {
        let below = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 2, name: "Below",
            rect: Rect(topLeftX: -100, topLeftY: 1080, width: 1300, height: 900), isMain: false,
            visibleFrame: Rect(topLeftX: -100, topLeftY: 1104, width: 1300, height: 876),
        )
        let (day, first, second, window) = floatingPair(lifecycleMonitors(1) + [below])
        window.setAxFrame(Point(x: 200, y: 830), nil)
        try await day.command("\(move) down")
        XCTAssertTrue(window.parent === second.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 200, topLeftY: 1104, width: 600, height: 400)])
        try await day.command("\(move) up")
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)
        XCTAssertTrue(globalFocus.windowOrNil === window)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 200, topLeftY: 680, width: 600, height: 400)])
    }

    func testOffsetGapStopsButLargeStepThroughSharedEdgeFitsOnImmediateNeighbour() async throws {
        let narrow = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 2, name: "Narrow",
            rect: Rect(topLeftX: 1920, topLeftY: 500, width: 400, height: 500), isMain: false,
        )
        let far = LifecycleMonitor(
            monitorAppKitNsScreenScreensId: 3, name: "Far",
            rect: Rect(topLeftX: 2320, topLeftY: 0, width: 1500, height: 1080), isMain: false,
        )
        let (day, first, second, window) = floatingPair(lifecycleMonitors(1) + [narrow, far])
        window.setAxFrame(Point(x: 1320, y: 100), nil)
        try await day.command("\(move) --floating-pixels 1000 right")
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1320, topLeftY: 100, width: 600, height: 400)])
        window.setAxFrame(Point(x: 1320, y: 350), nil)
        try await day.command("\(move) --floating-pixels 1000 right")
        XCTAssertTrue(window.parent === second.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1920, topLeftY: 500, width: 400, height: 400)])
    }

    func testStaleFrameReadCannotTransferRemappedOrRepositionedWindow() async throws {
        let (day, first, _, window) = floatingPair()
        window.setAxFrame(Point(x: 1600, y: 100), nil)
        window.onGetAxRect = { window.invalidateNativeWindowGeometry() }
        try await day.command("\(move) right", expecting: 2)
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 1600, topLeftY: 100, width: 600, height: 400)])

        window.onGetAxRect = { window.setAxFrame(Point(x: 10, y: 20), nil) }
        try await day.command("\(move) right", expecting: 2)
        XCTAssertTrue(window.parent === first.floatingWindowsContainer)
        try await day.assertFrames([window], equalTo: [Rect(topLeftX: 10, topLeftY: 20, width: 600, height: 400)])
    }
}
