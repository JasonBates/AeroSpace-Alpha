@testable import AppBundle
import Common
import XCTest

@MainActor
final class IndependentHiddenTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testIndependentResizeLeavesBothInvisibleAndVisibleSiblingsAlone() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let tile = TestWindow.new(id: 1, parent: root)
        let visible = TestWindow.new(id: 2, parent: root)
        let hidden = TestWindow.new(id: 3, parent: root)
        XCTAssertTrue(tile.focusWindow())
        try await workspace.layoutWorkspace()
        hidden.lifeStatus = .invisible
        try await workspace.layoutWorkspace()
        let first = try XCTUnwrap(tile.lastAppliedLayoutPhysicalRect).width
        let second = try XCTUnwrap(visible.lastAppliedLayoutPhysicalRect).width
        let retained = hidden.hWeight
        let command = parseCommand("resize --independent width +100").cmdOrDie
        let result = await command.run(.defaultEnv, .emptyStdin)
        XCTAssertEqual(result.exitCode.rawValue, 0)
        try await workspace.layoutWorkspace()
        XCTAssertEqual(try XCTUnwrap(tile.lastAppliedLayoutPhysicalRect).width, first + 100, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(visible.lastAppliedLayoutPhysicalRect).width, second, accuracy: 0.000_001)
        XCTAssertEqual(hidden.hWeight, retained)
        hidden.lifeStatus = .alive
        try await workspace.layoutWorkspace()
        XCTAssertEqual(try XCTUnwrap(hidden.lastAppliedLayoutPhysicalRect).width, retained, accuracy: 0.000_001)
        XCTAssertNil(workspace.adaptiveWidthAdjustment)
    }

    func testHiddenSiblingKeepsShareThroughChainedAbsoluteAndRelativeResizesWithGaps() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        config.gaps.inner.horizontal = .constant(17)
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let tile = TestWindow.new(id: 1, parent: root)
        let hidden = TestWindow.new(id: 2, parent: root)
        let visible = TestWindow.new(id: 3, parent: root)
        XCTAssertTrue(tile.focusWindow())
        try await workspace.layoutWorkspace()
        let original = try XCTUnwrap(hidden.lastAppliedLayoutPhysicalRect).width
        let retained = hidden.hWeight
        hidden.lifeStatus = .invisible
        try await workspace.layoutWorkspace()
        let siblingWidth = try XCTUnwrap(visible.lastAppliedLayoutPhysicalRect).width
        let visiblePool = tile.hWeight + visible.hWeight

        // All three commands run before macOS has received any new frame.
        for request in ["+50", "785", "-15"] {
            let result = await parseCommand("resize --independent width \(request)").cmdOrDie.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(result.exitCode.rawValue, 0)
            XCTAssertEqual(visible.hWeight + tile.hWeight, visiblePool, accuracy: 0.000_001)
            XCTAssertEqual(hidden.hWeight, retained)
        }
        try await workspace.layoutWorkspace()
        XCTAssertEqual(try XCTUnwrap(tile.lastAppliedLayoutPhysicalRect).width, 770, accuracy: 0.000_001)
        XCTAssertEqual(try XCTUnwrap(visible.lastAppliedLayoutPhysicalRect).width, siblingWidth, accuracy: 0.000_001)
        hidden.lifeStatus = .alive
        try await workspace.layoutWorkspace()
        XCTAssertEqual(try XCTUnwrap(hidden.lastAppliedLayoutPhysicalRect).width, original, accuracy: 0.000_001)
        XCTAssertEqual(hidden.hWeight, retained, accuracy: 0.000_001)
        XCTAssertNil(workspace.adaptiveWidthAdjustment)
    }
}
