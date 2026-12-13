@testable import AppBundle
import Common
import XCTest

@MainActor
final class WindowCornerParkingTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        setMonitorInfosForTests(lifecycleMonitors(2))
    }

    private let frame = Rect(topLeftX: 240, topLeftY: 135, width: 480, height: 540)
    private let parking = WindowCornerParking()

    func testRepeatedHidesOnAnotherScreenKeepTheFirstFloatingPosition() async throws {
        let workspace = Workspace.get(byName: "hidden")
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: frame)
        let monitor = lifecycleMonitors(2)[1]
        try await parking.hide(window, in: .bottomLeftCorner, on: monitor, appId: nil)
        XCTAssertTrue(parking.isHidden)
        let left = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(left?.topLeftCorner, Point(x: 1441, y: 1079))
        XCTAssertEqual(window.lastFloatingSize, frame.size)
        window.onGetAxRect = { XCTFail("Repeated hiding must preserve the original frame") }
        try await parking.hide(window, in: .bottomRightCorner, on: monitor, appId: .zoom)
        window.onGetAxRect = nil
        let right = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(right?.topLeftCorner, monitor.visibleRect.bottomRightCorner)
        parking.reveal(window)
        parking.reveal(window)
        XCTAssertFalse(parking.isHidden)
        let restored = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(restored, frame)
        XCTAssertEqual(window.frameReasons, [.hide, .hide, .reveal])
    }

    func testSwapDuringSizeReadOrWorkspaceSwitchDuringFrameReadDiscardsPendingHide() async throws {
        let workspace = Workspace.get(byName: "hidden")
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: frame)
        window.onGetAxSize = { window.invalidateNativeWindowGeometry() }
        window.onGetAxRect = { XCTFail("Stale size must not trigger a second AX read") }
        try await parking.hide(window, in: .bottomLeftCorner, on: nil, appId: nil)
        XCTAssertFalse(parking.isHidden)
        window.onGetAxRect = { XCTAssertTrue(workspace.focusWorkspace()) }
        try await parking.hide(window, in: .bottomRightCorner, on: nil, appId: nil)
        XCTAssertFalse(parking.isHidden)
        XCTAssertTrue(window.frameReasons.isEmpty)
        XCTAssertNil(window.lastFloatingSize)
    }

    func testTiledWindowReappliesUnchangedFrameAfterParking() async throws {
        let workspace = Workspace.get(byName: "hidden")
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.applyTiledFrame(frame)
        try await parking.hide(window, in: .bottomRightCorner, on: nil, appId: nil)
        XCTAssertNil(window.lastAppliedLayoutPhysicalRect)
        parking.reveal(window)
        XCTAssertFalse(parking.isHidden)
        window.applyTiledFrame(frame)
        XCTAssertEqual(window.frameReasons, [.tile, .hide, .tile])
    }
}
