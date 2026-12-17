@testable import AppBundle
import Foundation
import os
import XCTest

final class WindowListJobTest: XCTestCase {
    func testCancelledReadReleasesSessionAndCannotCommitLate() async throws {
        let read = WindowListJob<Int>(interruptible: true)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let finished = DispatchSemaphore(value: 0)
        let committed = OSAllocatedUnfairLock(initialState: false)
        let task = Task.detached {
            try await read.run(on: .main) { _ in
                defer { finished.signal() }
                started.signal()
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
                try read.beginChanges()
                committed.withLock { $0 = true }
                return 42
            }
        }
        XCTAssertEqual(started.wait(timeout: .now() + 3), .success)
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("A cancelled read returned a snapshot")
        } catch is CancellationError {}
        release.signal()
        XCTAssertEqual(finished.wait(timeout: .now() + 3), .success)
        XCTAssertFalse(committed.withLock { $0 })
    }

    func testCancellationWaitsOnceChangesHaveBegun() async throws {
        let read = WindowListJob<Int>(interruptible: true)
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let task = Task.detached {
            try await read.run(on: .main) { _ in
                try read.beginChanges()
                started.signal()
                XCTAssertEqual(release.wait(timeout: .now() + 3), .success)
                return 42
            }
        }
        XCTAssertEqual(started.wait(timeout: .now() + 3), .success)
        task.cancel()
        release.signal()
        let result = try await task.value
        XCTAssertEqual(result, 42)
    }

    func testCancellationBeforeSubmissionDoesNotRunWorker() async throws {
        let read = WindowListJob<Int>(interruptible: true)
        let task = Task.detached {
            while !Task.isCancelled { await Task.yield() }
            return try await read.run(on: .main) { _ in
                XCTFail("A cancelled job ran")
                return 1
            }
        }
        task.cancel()
        do {
            _ = try await task.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
    }

    func testIncompleteEnumerationIsNotNecessarilyATimeout() {
        var state = WindowEnumerationState()
        XCTAssertFalse(state.result(windows: [:], read: .unavailable).timedOut)
        state.pendingFocus = 1
        XCTAssertFalse(state.result(windows: [:], read: .complete).timedOut)
        let timeout = state.result(windows: [:], read: .timedOut)
        XCTAssertTrue(timeout.timedOut)
        XCTAssertTrue(timeout.shouldRetry)
    }

    @MainActor func testTimedOutAppKeepsItsStateForOnePassOnly() async throws {
        setUpWorkspacesForTests()
        config.automaticallyUnhideMacosHiddenApps = true
        let root = globalFocus.workspace.rootTilingContainer
        let app = TestApp(pid: 17)
        let slow = TestWindow.new(id: 1, parent: root, app: app)
        let fast = TestWindow.new(id: 2, parent: root, app: TestApp(pid: 18))
        slow.isMacosFullscreenForTest = true
        fast.isMacosFullscreenForTest = true
        try await normalizeLayoutReason(skipping: [app.pid])
        XCTAssertEqual(slow.layoutReason, .standard)
        XCTAssertNotEqual(fast.layoutReason, .standard)
        try await normalizeLayoutReason()
        XCTAssertNotEqual(slow.layoutReason, .standard)
    }
}
