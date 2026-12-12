@testable import AppBundle
import Combine
import Common
import Testing
import XCTest

@MainActor
final class TrayTextTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    // updateTrayText runs on every refresh session. Each @Published notification re-renders the menu bar
    func testUpdateTrayTextDoesNotPublishUnchangedValues() {
        XCTAssertTrue(Workspace.get(byName: "a").focusWorkspace())
        updateTrayText()
        var notifications = 0
        let subscription = TrayMenuModel.shared.objectWillChange.sink { notifications += 1 }
        defer { subscription.cancel() }

        updateTrayText()
        assertEquals(notifications, 0)

        XCTAssertTrue(Workspace.get(byName: "b").focusWorkspace())
        notifications = 0
        updateTrayText()
        XCTAssertTrue(notifications > 0)
    }
}
