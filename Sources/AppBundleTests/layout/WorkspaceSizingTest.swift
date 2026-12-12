@testable import AppBundle
import Common
import XCTest

@MainActor
final class WorkspaceSizingTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testResizeAndLayoutAgreeOnTheLoneWindowWidthWithEitherPolicy() async throws {
        let workspace = globalFocus.workspace
        let tile = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        XCTAssertTrue(tile.focusWindow())
        config.singleWindowWidthRules = [SingleWindowWidthRule(minMonitorWidth: 0, widthPercent: 50)]
        config.adaptiveLayout.oneColumnWidthPercent = 40
        for enabled in [false, true] {
            config.adaptiveLayout.enabled = .constant(enabled)
            let expectedBase: CGFloat = enabled ? 768 : 960
            let sizing = WorkspaceSizing(workspace)
            XCTAssertEqual(sizing.baseWidth(for: tile), expectedBase)
            let command = parseCommand("resize width 1100").cmdOrDie
            let result = await command.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(result.exitCode.rawValue, 0)
            XCTAssertEqual(tile.singleWindowWidthAdjustment, 1100 - expectedBase)
            XCTAssertEqual(sizing.workspaceFrame().bounds.width, 1100)
            let plan = try XCTUnwrap(workspace.planTiling())
            XCTAssertEqual(plan.region.virtual.width, 1100)
            XCTAssertEqual(plan.region.virtual.minX, 410)
        }
    }

    func testDisabledPolicyDelegatesWithoutTouchingTileWeights() {
        config.adaptiveLayout.enabled = .constant(false)
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let tile = TestWindow.new(id: 1, parent: root, adaptiveWeight: 700)
        let sibling = TestWindow.new(id: 2, parent: root, adaptiveWeight: 500)
        let sizing = WorkspaceSizing(workspace)
        XCTAssertNil(sizing.baseWidth(for: tile))
        XCTAssertFalse(sizing.resizeColumn(tile, in: root, independent: true) { _ in
            XCTFail("A disabled policy must leave the command to normal resize")
            return 800
        })
        XCTAssertEqual([tile.hWeight, sibling.hWeight], [700, 500])
        XCTAssertNil(workspace.adaptiveWidthAdjustment)
    }

    func testLearnedFloorStillAppliesWithAdaptiveLayoutOff() {
        config.adaptiveLayout.enabled = .constant(false)
        config.adaptiveLayout.minimumWindowWidthPercent = 95
        let workspace = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let second = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        first.observedMinimumSize = ObservedMinimumSize(width: 320)
        let sizing = WorkspaceSizing(workspace)
        let widths = sizing.columnWidths([first, second], desired: [100, 900], width: 1000, gap: 10)
        XCTAssertEqual(widths, [325, 675])
    }
}
