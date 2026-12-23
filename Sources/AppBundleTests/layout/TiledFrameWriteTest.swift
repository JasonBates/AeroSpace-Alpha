@testable import AppBundle
import Common
import Testing
import XCTest

@MainActor
final class TiledFrameWriteTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    func testTransientRefusalRetriesEvenWhenOnlyThePositionChanged() async throws {
        let workspace = globalFocus.workspace
        let original = Rect(topLeftX: 100, topLeftY: 60, width: 1920, height: 1079)
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer, rect: original)
        window.rejectAxFrameChangesForTest = true
        try await workspace.layoutWorkspace()
        let desired = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
        window.rejectAxFrameChangesForTest = false
        for _ in 0 ..< 3 { try await workspace.layoutWorkspace() }
        let actual = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(actual, desired)
        XCTAssertEqual(window.setAxFrameCallCountForTest, 2)
    }

    func testTwoRefusalsRecoverWhenTheWindowNextResponds() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let initialRequests = enumerationRetryRequestsForTests.count
        window.rejectAxFrameChangesForTest = true
        try await workspace.layoutWorkspace()
        try await workspace.layoutWorkspace()
        let target = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
        XCTAssertEqual(Array(enumerationRetryRequestsForTests.dropFirst(initialRequests)), [.window(window.windowId)])

        config.automaticallyUnhideMacosHiddenApps = true
        window.macosStateReadTimesOutForTest = true
        try await normalizeLayoutReason()
        try await workspace.layoutWorkspace()
        XCTAssertEqual(window.setAxFrameCallCountForTest, 2)
        // An intervening layout that finds the app still hung must not
        // consume the retry for the first confirmed response.
        window.applyTiledFrame(target, now: .now + .seconds(2))
        XCTAssertEqual(window.setAxFrameCallCountForTest, 3)
        window.macosStateReadTimesOutForTest = false
        window.rejectAxFrameChangesForTest = false
        try await normalizeLayoutReason()
        for _ in 0 ..< 10 { try await workspace.layoutWorkspace() }
        let actual = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(actual, target)
        XCTAssertEqual(window.frameReasons, [.tile, .retry, .retry, .retry])
    }

    func testStandaloneLayoutCanRecoverAfterTwoRefusalsWithoutANativeStateRead() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.rejectAxFrameChangesForTest = true
        try await workspace.layoutWorkspace()
        try await workspace.layoutWorkspace()
        let target = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
        window.rejectAxFrameChangesForTest = false
        window.applyTiledFrame(target, now: .now + .seconds(2))
        try await workspace.layoutWorkspace()
        let actual = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(actual, target)
        XCTAssertEqual(window.setAxFrameCallCountForTest, 3)
    }

    func testResponsiveRefusalStopsSchedulingAndCanRecoverOnALaterLayout() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.rejectAxFrameChangesForTest = true
        try await workspace.layoutWorkspace()
        try await workspace.layoutWorkspace()
        let target = try XCTUnwrap(window.lastAppliedLayoutPhysicalRect)
        let requests = enumerationRetryRequestsForTests.count
        for _ in 0 ..< 10 {
            _ = confirmedNativeState(.res(.normal), for: window, in: workspace)
            try await workspace.layoutWorkspace()
        }
        XCTAssertEqual(window.setAxFrameCallCountForTest, 3)
        XCTAssertEqual(enumerationRetryRequestsForTests.count, requests)
        window.rejectAxFrameChangesForTest = false
        window.applyTiledFrame(target, now: .now + .seconds(31))
        try await workspace.layoutWorkspace()
        let actual = try await window.getAxRect(.nonCancellable)
        XCTAssertEqual(actual, target)
        XCTAssertEqual(window.setAxFrameCallCountForTest, 4)
    }

    func testOnlyOneImmediateRetryPerTarget() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.rejectAxFrameChangesForTest = true
        for _ in 0 ..< 10 { try await workspace.layoutWorkspace() }
        XCTAssertEqual(window.setAxFrameCallCountForTest, 2)
        config.adaptiveLayout.enabled = .constant(true)
        for _ in 0 ..< 10 { try await workspace.layoutWorkspace() }
        XCTAssertEqual(window.setAxFrameCallCountForTest, 4)
    }

    func testLateRejectionCannotRetryANewerWriteToTheSameFrame() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.rejectAxFrameChangesForTest = true
        window.delayFrameRejection = true
        try await workspace.layoutWorkspace()
        let rejectFirst = try XCTUnwrap(window.delayedFrameRejection)

        window.rejectAxFrameChangesForTest = false
        config.adaptiveLayout.enabled = .constant(true)
        try await workspace.layoutWorkspace()
        config.adaptiveLayout.enabled = .constant(false)
        try await workspace.layoutWorkspace()
        rejectFirst()
        try await workspace.layoutWorkspace()
        XCTAssertEqual(window.setAxFrameCallCountForTest, 3)
    }

    func testSupersededRetryCannotScheduleAnotherRefresh() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.rejectAxFrameChangesForTest = true
        try await workspace.layoutWorkspace()
        window.delayFrameRejection = true
        try await workspace.layoutWorkspace()
        let rejectRetry = try XCTUnwrap(window.delayedFrameRejection)
        let requests = enumerationRetryRequestsForTests.count
        window.rejectAxFrameChangesForTest = false
        config.adaptiveLayout.enabled = .constant(true)
        try await workspace.layoutWorkspace()
        rejectRetry()
        try await workspace.layoutWorkspace()
        XCTAssertEqual(enumerationRetryRequestsForTests.count, requests)
        XCTAssertEqual(window.frameReasons, [.tile, .retry, .tile])
    }

    func testNativeRemapDiscardsALateRejection() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        window.rejectAxFrameChangesForTest = true
        window.delayFrameRejection = true
        try await workspace.layoutWorkspace()
        let rejectFirst = try XCTUnwrap(window.delayedFrameRejection)

        window.invalidateNativeWindowGeometry()
        window.rejectAxFrameChangesForTest = false
        try await workspace.layoutWorkspace()
        rejectFirst()
        try await workspace.layoutWorkspace()
        XCTAssertEqual(window.setAxFrameCallCountForTest, 2)
    }

    func testAcceptedFrameSuppressesRedundantWrites() async throws {
        let workspace = globalFocus.workspace
        let window = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        for _ in 0 ..< 10 { try await workspace.layoutWorkspace() }
        XCTAssertEqual(window.setAxFrameCallCountForTest, 1)
    }
}
