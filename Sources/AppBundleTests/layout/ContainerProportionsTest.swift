@testable import AppBundle
import Common
import XCTest

@MainActor
final class ContainerProportionsTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testFlattenedRootDiscardsOldProportionsUntilLayoutCommits() async throws {
        config.adaptiveLayout.enabled = .constant(true)
        config.enableNormalizationFlattenContainers = true
        let workspace = globalFocus.workspace
        let root = workspace.rootTilingContainer
        let child = TilingContainer.newVTiles(parent: root, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        let first = TestWindow.new(id: 1, parent: child)
        let second = TestWindow.new(id: 2, parent: child)
        try await workspace.layoutWorkspace()
        let original = try XCTUnwrap(root.adaptiveLayoutProportionCache)
        XCTAssertEqual(original.participatingChildren, [ObjectIdentifier(child)])

        workspace.normalizeContainers()

        XCTAssertTrue(workspace.rootTilingContainer === root)
        XCTAssertEqual(root.orientation, .v)
        XCTAssertNil(root.adaptiveLayoutProportionCache)
        let plan = try XCTUnwrap(workspace.planTiling())
        let expected = try XCTUnwrap(plan.containers.first?.cache)
        XCTAssertEqual(expected.orientation, .v)
        XCTAssertEqual(expected.participatingChildren, [ObjectIdentifier(first), ObjectIdentifier(second)])
        XCTAssertNil(root.adaptiveLayoutProportionCache)
        try await workspace.layoutWorkspace()
        XCTAssertEqual(root.adaptiveLayoutProportionCache, expected)
    }
}
