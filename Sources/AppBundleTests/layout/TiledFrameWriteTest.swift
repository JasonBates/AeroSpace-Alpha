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

    func testPermanentRefusalRetriesOnlyOncePerTarget() async throws {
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
