@testable import AppBundle
import Common
import Testing
import XCTest

@MainActor
final class MoveWithMouseTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    // Some apps report AXMoved on every position write. Refreshing on AXMoved of a window hidden in the corner makes
    // hideInCorner re-trigger the refresh session forever
    func testMovedHiddenInCornerWindowDoesNotScheduleRefresh() async throws {
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: name).rootTilingContainer)
        window.isHiddenInCornerForTest = true
        let before = activeRefreshTask

        try await onWindowMoved(window, "AXMoved")

        XCTAssertTrue(activeRefreshTask == before)
    }
}
