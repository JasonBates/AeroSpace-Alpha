@testable import AppBundle
import Common
import Testing
import XCTest

@MainActor
final class LayoutRegressionTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testResizeSixStackedWindowsWithNoSpareHeight() async throws {
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        root.changeOrientation(.v)
        let windows = (1 ... 6).map { TestWindow.new(id: OpaqueWindowId(UInt64($0)), parent: root) }
        try await workspace.layoutWorkspace()
        assertTrue(windows[0].focusWindow())

        // 1079 points divided six ways gives fractional floors. No sibling can donate height.
        let result = await parseCommand("resize height +10").cmdOrDie.run(.defaultEnv, .emptyStdin)
        assertEquals(result.exitCode.rawValue, 0)
        try await workspace.layoutWorkspace()
        for window in windows {
            let frame = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
            XCTAssertEqual(frame.height, 1079.0 / 6, accuracy: 0.001)
        }
    }

    func testMovingFloatingWindowToAnotherWorkspaceRestoresItsPreFocusFrame() async throws {
        let workspace = globalFocus.workspace
        let original = Rect(topLeftX: 70, topLeftY: 80, width: 500, height: 400)
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: original)
        assertTrue(window.focusWindow())
        _ = await parseCommand("focus-mode").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()
        let focused = try await window.getAxRect(.nonCancellable)
        XCTAssertNotEqual(focused?.size, original.size)

        _ = await parseCommand("move-node-to-workspace --focus-follows-window another").cmdOrDie.run(.defaultEnv, .emptyStdin)
        await FocusMode.shared.syncWithFocus()
        try await globalFocus.workspace.layoutWorkspace()
        XCTAssertEqual(globalFocus.workspace.name, "another")
        XCTAssertFalse(FocusMode.shared.isActive)
        let restored = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, original)
    }

    func testReenableRetilesWindowsMovedWhileDisabled() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        let initial = try await window.getAxRect(.nonCancellable)
        _ = await parseCommand("enable off").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()
        window.setAxFrame(Point(x: 100, y: 100), CGSize(width: 800, height: 600))

        _ = await parseCommand("enable on").cmdOrDie.run(.defaultEnv, .emptyStdin)
        try await workspace.layoutWorkspace()
        let current = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(current, initial)
    }

    func testLoneAdaptiveWindowResizesFromItsLearnedMinimum() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        assertTrue(window.focusWindow())
        window.appMinimumSizeForTest = CGSize(width: 800, height: 0)
        try await workspace.layoutWorkspace()
        try await window.confirmObservedMinimumSize(requested: try XCTUnwrap(window.lastAppliedLayoutPhysicalRect).size)
        try await workspace.layoutWorkspace()
        XCTAssertEqual(window.observedMinimumSize.width, 800)

        for (command, expectedWidth) in [("width 900", 900.0), ("width -400", 800.0), ("smart +100", 900.0)] {
            _ = await parseCommand("resize \(command)").cmdOrDie.run(.defaultEnv, .emptyStdin)
            try await workspace.layoutWorkspace()
            let frame = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
            XCTAssertEqual(frame.width, expectedWidth, accuracy: 0.001, command)
            XCTAssertEqual(frame.center.x, 960, accuracy: 0.001, command)
        }
    }

    func testSmartResizeScalesBothFloatingSidesWhenOneReachesItsMinimum() async throws {
        let original = Rect(topLeftX: 50, topLeftY: 50, width: 400, height: 200)
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.floatingWindowsContainer, rect: original)
        assertTrue(window.focusWindow())
        _ = await parseCommand("resize smart 100").cmdOrDie.run(.defaultEnv, .emptyStdin)
        let frame = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(frame?.size, CGSize(width: 200, height: 100))
        XCTAssertEqual(frame?.center, original.center)
    }
}
