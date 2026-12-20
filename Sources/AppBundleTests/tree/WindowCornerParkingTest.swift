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

    private func parkingWritePreflight(target: Point, readOnly: Bool, readPosition: () -> ResOrTimeout<Point?>) -> WindowOperationOutcome? {
        backgroundFramePreflight(reason: .repark, target: target, size: nil, readOnly: readOnly, observed: nil, readPosition: readPosition)
    }

    func testParkingAcceptsOnlyTheCoveredColumnAfterMacOSConstrainsTheTitleBar() {
        for x: CGFloat in [-479, 5119] {
            let target = Point(x: x, y: 1439)
            func checkPosition(_ x: CGFloat, _ y: CGFloat) -> WindowOperationOutcome? {
                let observed = Rect(topLeftX: x, topLeftY: y, width: 480, height: 540)
                return backgroundFramePreflight(reason: .repark, target: target, size: nil, readOnly: false, observed: observed) {
                    XCTFail("An observed frame should avoid an AX request")
                    return .timeout
                }
            }
            XCTAssertEqual(checkPosition(x, 1376), .skipped)
            XCTAssertEqual(checkPosition(x, 1440 - hideCornerCoverHeight), .skipped)
            XCTAssertNil(checkPosition(x, 1439 - hideCornerCoverHeight))
            XCTAssertNil(checkPosition(x - 1, 1376))
            XCTAssertNil(checkPosition(x + 1, 1376))
            XCTAssertNil(checkPosition(x, 1440))
            XCTAssertEqual(parkingWritePreflight(target: target, readOnly: false) { .res(Point(x: x, y: 1376)) }, .skipped)
        }
    }

    func testOnlyMatchingFullscreenFramesCanSkipGeometryWrites() {
        func checkFrame(_ observed: Rect?, reason: WindowFrameReason = .fullscreen) -> WindowOperationOutcome? {
            backgroundFramePreflight(reason: reason, target: frame.topLeftCorner, size: frame.size, readOnly: false, observed: observed) {
                XCTFail("A fullscreen check must not ask the app for its position")
                return .timeout
            }
        }
        XCTAssertEqual(checkFrame(frame), .skipped)
        XCTAssertNil(checkFrame(nil))
        var moved = frame
        moved.topLeftY += 1
        XCTAssertNil(checkFrame(moved))
        var resized = frame
        resized.width -= 1
        XCTAssertNil(checkFrame(resized))
        XCTAssertNil(checkFrame(frame, reason: .tile))
        XCTAssertNil(checkFrame(frame, reason: .hide))
        XCTAssertNil(checkFrame(frame, reason: .repark))
        XCTAssertNil(checkFrame(frame, reason: .reveal))
    }

    func testParkingSkipsOnlyAnObservedMatchAndRechecksAfterExternalMoves() {
        let target = lifecycleMonitors(2)[1].visibleRect.bottomRightCorner
        var position = frame.topLeftCorner
        func preflight(_ point: Point) -> WindowOperationOutcome? {
            parkingWritePreflight(target: point, readOnly: false) { .res(position) }
        }

        XCTAssertNil(preflight(target))
        XCTAssertNil(preflight(target)) // Rejected first write
        position = target
        XCTAssertEqual(preflight(target), .skipped)
        XCTAssertNil(preflight(lifecycleMonitors(2)[0].visibleRect.bottomRightCorner))
        position = frame.topLeftCorner
        XCTAssertNil(preflight(target))
    }

    func testParkingDistinguishesUnavailablePositionFromStalledWorkerAndReadOnly() {
        let point = frame.topLeftCorner
        XCTAssertNil(parkingWritePreflight(target: point, readOnly: false) { .res(nil) })
        XCTAssertEqual(parkingWritePreflight(target: point, readOnly: false) { .timeout }, .timeout)
        let outcome = parkingWritePreflight(target: point, readOnly: true) {
            XCTFail("Reading the native position is unnecessary in read-only mode")
            return .res(nil)
        }
        XCTAssertEqual(outcome, .readOnly)
    }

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
        XCTAssertEqual(window.frameReasons, [.hide, .repark, .reveal])
    }

    func testSwapOrWorkspaceSwitchDuringFrameReadDiscardsPendingHide() async throws {
        let workspace = Workspace.get(byName: "hidden")
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: frame)
        window.onGetAxSize = { XCTFail("The initial frame already contains the size") }
        window.onGetAxRect = { window.invalidateNativeWindowGeometry() }
        try await parking.hide(window, in: .bottomLeftCorner, on: nil, appId: nil)
        XCTAssertFalse(parking.isHidden)
        window.onGetAxRect = { XCTAssertTrue(workspace.focusWorkspace()) }
        try await parking.hide(window, in: .bottomRightCorner, on: nil, appId: nil)
        XCTAssertFalse(parking.isHidden)
        XCTAssertTrue(window.frameReasons.isEmpty)
        XCTAssertNil(window.lastFloatingSize)
    }

    func testLeftReparkReadsLiveWidthAndRejectsAStaleReply() async throws {
        let workspace = Workspace.get(byName: "hidden")
        let window = TestWindow.new(id: 1, parent: workspace.floatingWindowsContainer, rect: frame)
        window.onGetAxSize = { XCTFail("First hide should use the frame") }
        try await parking.hide(window, in: .bottomLeftCorner, on: nil, appId: nil)
        window.onGetAxSize = { window.invalidateNativeWindowGeometry() }
        try await parking.hide(window, in: .bottomLeftCorner, on: nil, appId: nil)
        XCTAssertNil(window.onGetAxSize)
        XCTAssertEqual(window.frameReasons, [.hide])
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
