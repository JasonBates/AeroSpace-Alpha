@testable import AppBundle
import Common
import XCTest

@MainActor
final class ResizeGestureTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    override func tearDown() async throws { try await resetManipulatedWithMouseIfPossible() }

    func testCancellationDuringNativeReadRefusesFurtherChangesUntilRelease() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let first = TestWindow.new(id: 1, parent: root)
        TestWindow.new(id: 2, parent: root)
        try await workspace.layoutWorkspace()
        let initial = try XCTUnwrap(first.lastAppliedLayoutPhysicalRect)
        first.setAxFrame(nil, CGSize(width: initial.width + 40, height: initial.height))
        try await resizeWithMouse(first)
        let retained = root.children.map(\.hWeight)
        cancelResizeWithMouseGesture(for: Workspace.get(byName: "other"))
        XCTAssertNotNil(currentResizeAnchor(for: workspace))

        first.setAxFrame(nil, CGSize(width: initial.width + 100, height: initial.height))
        first.onGetAxRect = { cancelResizeWithMouseGesture(for: workspace) }
        try await resizeWithMouse(first)
        first.onGetAxRect = nil
        try await resizeWithMouse(first)
        XCTAssertEqual(root.children.map(\.hWeight), retained)
        XCTAssertNil(currentResizeAnchor(for: workspace))
        try await resetManipulatedWithMouseIfPossible()
        XCTAssertNil(currentlyManipulatedWithMouseWindowId)
        XCTAssertNil(first.lastAppliedLayoutPhysicalRect)

        try await workspace.layoutWorkspace()
        let next = try XCTUnwrap(first.lastAppliedLayoutPhysicalRect)
        first.setAxFrame(nil, CGSize(width: next.width + 25, height: next.height))
        try await resizeWithMouse(first)
        XCTAssertEqual(first.hWeight, retained[0] + 25, accuracy: 0.001)
    }

    func testDisabledAdaptiveLayoutUsesSameHiddenSharesForCommandAndDrag() async throws {
        config.adaptiveLayout.enabled = .constant(false)
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let first = TestWindow.new(id: 1, parent: root)
        let hidden = TestWindow.new(id: 2, parent: root)
        let last = TestWindow.new(id: 3, parent: root)
        XCTAssertTrue(first.focusWindow())
        try await workspace.layoutWorkspace()
        let retained = hidden.hWeight
        hidden.lifeStatus = .invisible
        try await workspace.layoutWorkspace()
        let baseline = try XCTUnwrap(first.lastAppliedLayoutPhysicalRect)
        let weights = root.children.map(\.hWeight)
        first.setAxFrame(nil, CGSize(width: baseline.width + 75, height: baseline.height))
        try await resizeWithMouse(first)
        let resized = root.children.map(\.hWeight)
        XCTAssertGreaterThan(first.hWeight, weights[0])
        XCTAssertLessThan(last.hWeight, weights[2])
        XCTAssertEqual(hidden.hWeight, retained)
        XCTAssertNil(currentResizeAnchor(for: workspace))
        first.setAxFrame(baseline.topLeftCorner, baseline.size)
        try await resizeWithMouse(first)
        try await resetManipulatedWithMouseIfPossible()
        XCTAssertEqual(root.children.map(\.hWeight), weights)

        let command = parseCommand("resize --independent width +75").cmdOrDie
        let result = await command.run(.defaultEnv, .emptyStdin)
        XCTAssertEqual(result.exitCode.rawValue, 0)
        XCTAssertEqual(root.children.map(\.hWeight), resized)
        try await workspace.layoutWorkspace()
        XCTAssertEqual(try XCTUnwrap(first.lastAppliedLayoutPhysicalRect).width, baseline.width + 75, accuracy: 0.001)
        hidden.lifeStatus = .alive
        try await workspace.layoutWorkspace()
        XCTAssertEqual(hidden.hWeight, retained, accuracy: 0.001)
    }

    func testOrdinaryDragBorrowsOnlyAcrossTheMovedDivider() async throws {
        config.adaptiveLayout.enabled = .constant(false)
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let left = TestWindow.new(id: 1, parent: root)
        let middle = TestWindow.new(id: 2, parent: root)
        let right = TestWindow.new(id: 3, parent: root)
        try await workspace.layoutWorkspace()
        let weights = root.children.map(\.hWeight)
        for dragLeft in [true, false] {
            let baseline = try XCTUnwrap(middle.lastAppliedLayoutPhysicalRect)
            let origin = Point(x: baseline.minX - (dragLeft ? 60 : 0), y: baseline.minY)
            middle.setAxFrame(origin, CGSize(width: baseline.width + 60, height: baseline.height))
            try await resizeWithMouse(middle)
            XCTAssertEqual(middle.hWeight, weights[1] + 60, accuracy: 0.001)
            XCTAssertEqual(left.hWeight, weights[0] - (dragLeft ? 60 : 0), accuracy: 0.001)
            XCTAssertEqual(right.hWeight, weights[2] - (dragLeft ? 0 : 60), accuracy: 0.001)
            try await workspace.layoutWorkspace()
            middle.setAxFrame(baseline.topLeftCorner, baseline.size)
            try await resizeWithMouse(middle)
            XCTAssertEqual(root.children.map(\.hWeight), weights)
            try await resetManipulatedWithMouseIfPossible()
            try await workspace.layoutWorkspace()
        }
    }

    func testLayoutReceivesAnchorExplicitlyAndRecentresOnRelease() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        let workspace = globalFocus.workspace
        let first = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        try await workspace.layoutWorkspace()
        let baseline = try XCTUnwrap(first.lastAppliedLayoutPhysicalRect)
        first.setAxFrame(nil, CGSize(width: 3000, height: baseline.height))
        try await resizeWithMouse(first)
        let anchor = try XCTUnwrap(currentResizeAnchor(for: workspace))
        let pinned = try XCTUnwrap(workspace.planTiling(anchor: anchor))
        let centered = try XCTUnwrap(workspace.planTiling())
        XCTAssertEqual(pinned.region.virtual.minX, baseline.minX, accuracy: 0.001)
        XCTAssertLessThan(centered.region.virtual.minX, pinned.region.virtual.minX)
        XCTAssertEqual(centered.region.virtual.width, pinned.region.virtual.width)
        try await workspace.layoutWorkspace()
        XCTAssertEqual(workspace.lastAppliedLayoutVirtualRect, pinned.region.virtual)
        try await resetManipulatedWithMouseIfPossible()
        XCTAssertNil(currentResizeAnchor(for: workspace))
        try await workspace.layoutWorkspace()
        XCTAssertEqual(workspace.lastAppliedLayoutVirtualRect, centered.region.virtual)
    }

    func testNativeRemapCannotReplayEitherAxisAfterNewLayoutSuppliesAFrame() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let left = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let first = TestWindow.new(id: 1, parent: left)
        TestWindow.new(id: 2, parent: left)
        TestWindow.new(id: 3, parent: root, adaptiveWeight: 1)
        try await workspace.layoutWorkspace()
        let baseline = try XCTUnwrap(first.lastAppliedLayoutPhysicalRect)
        first.setAxFrame(nil, CGSize(width: baseline.width + 80, height: baseline.height + 40))
        try await resizeWithMouse(first)
        XCTAssertNotNil(currentResizeAnchor(for: workspace))
        let columns = root.children.map(\.hWeight)
        let rows = left.children.map(\.vWeight)
        first.invalidateNativeWindowGeometry()
        XCTAssertNil(currentResizeAnchor(for: workspace))
        first.lastAppliedLayoutPhysicalRect = baseline
        first.setAxFrame(baseline.topLeftCorner, baseline.size)
        try await resizeWithMouse(first)
        XCTAssertEqual(root.children.map(\.hWeight), columns)
        XCTAssertEqual(left.children.map(\.vWeight), rows)
        try await resetManipulatedWithMouseIfPossible()
        try await workspace.layoutWorkspace()
        let fresh = try XCTUnwrap(first.lastAppliedLayoutPhysicalRect)
        first.setAxFrame(nil, CGSize(width: fresh.width - 20, height: fresh.height - 30))
        try await resizeWithMouse(first)
        XCTAssertEqual(left.hWeight, columns[0] - 20, accuracy: 0.001)
        XCTAssertEqual(first.vWeight, rows[0] - 30, accuracy: 0.001)
    }
}
