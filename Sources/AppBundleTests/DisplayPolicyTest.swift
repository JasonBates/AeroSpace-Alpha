@testable import AppBundle
import Common
import XCTest

final class DisplayPolicyTest: XCTestCase {
    func testFloatingMoveUsesProvidedDisplaysAndDoesNotSkipTheNearestOne() {
        let screens = lifecycleMonitors(3)
        let frame = Rect(topLeftX: -320, topLeftY: 60, width: 320, height: 260)
        let movement = FloatingMovement(monitors: screens)
        guard case .place(let monitor, let placed) = movement.plan(
            frame, from: screens[0], toward: .right, distance: 3000, acrossMonitors: true, action: .stop,
        ) else { return XCTFail("Expected a transfer") }
        XCTAssertEqual(monitor.rect, screens[1].rect)
        XCTAssertEqual(placed.maxX, screens[1].rect.maxX)
        XCTAssertEqual(placed.minY, frame.minY)
        let unplugged = FloatingMovement(monitors: [screens[0], screens[2]])
        guard case .reject = unplugged.plan(
            frame, from: screens[0], toward: .right, distance: 3000, acrossMonitors: true, action: .fail,
        ) else { return XCTFail("A gap cannot be crossed") }
    }

    func testWorkspaceParkingUsesDestinationDisplayForBothWindowAndCover() throws {
        let screens = lifecycleMonitors(3)
        let plan = WorkspaceParking(monitors: screens)
        let middle = try XCTUnwrap(plan.destination(for: screens[1]))
        XCTAssertNotEqual(middle.monitor.rect, screens[1].rect)
        XCTAssertEqual(middle.cover.monitorTopLeft, middle.monitor.rect.topLeftCorner)
        XCTAssertEqual(middle.cover.corner, middle.corner)
        XCTAssertNil(WorkspaceParking(monitors: []).destination(for: screens[0]))
    }
}
