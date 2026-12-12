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
}
