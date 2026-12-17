@testable import AppBundle
import Common
import os
import XCTest

@MainActor
func saveAndWaitForLayout(at url: URL, file: StaticString = #filePath, line: UInt = #line) {
    savePersistedLayoutIfChanged(to: url)
    XCTAssertTrue(flushPersistedLayout(until: .now() + .seconds(3)), file: file, line: line)
}

final class LayoutRecoveryTest: XCTestCase {
    private let id = PersistedWindowIdentity(nativeWindowId: 7, pid: 1, bundleId: "test.editor", launchedAtMillis: 30)
    private var layout: PersistedLayout {
        let saved = PersistedWindow(id: id, weight: 1, singleWindowWidthAdjustment: 75)
        let workspace = PersistedWorkspace(
            name: "work",
            root: PersistedContainer(children: [.window(saved)], layout: "tiles", orientation: "h", weight: 1),
            floating: [],
            parked: [],
        )
        let monitor = PersistedMonitor(topLeftX: 0, topLeftY: 0, visibleWorkspace: "work", workspaces: [workspace])
        return PersistedLayout(monitors: [monitor])
    }

    func testStartupSuppressesSavesAndAnnouncesEachMatchingWindowOnce() {
        var state = LayoutRecovery(layout)
        XCTAssertNil(state.snapshotForSave(layout))
        XCTAssertEqual(state.detect(51, identity: id, canPlaceLate: true), .awaitingRestore)
        XCTAssertEqual(state.beginRestore(), layout)
        XCTAssertNil(state.snapshotForSave(layout))
        XCTAssertEqual(state.finishRestore([id]), [51])
        XCTAssertNil(state.beginRestore())
        XCTAssertEqual(state.detect(52, identity: id, canPlaceLate: true), .newWindow)
        XCTAssertEqual(state.snapshotForSave(layout), layout)
        XCTAssertNil(state.snapshotForSave(PersistedLayout(monitors: [])))
    }

    private let url = FileManager.default.temporaryDirectory.appending(path: "layout-test-\(UUID().uuidString).json")

    func testSaveFailureLeavesNextAttemptArmed() {
        struct Failure: Error {}
        let attempts = OSAllocatedUnfairLock(initialState: 0)
        let writer = LayoutWriter { _, _ in
            try attempts.withLock { count in
                count += 1
                if count == 1 { throw Failure() }
            }
        }
        for _ in 1 ... 3 {
            writer.submit(layout, to: url)
            XCTAssertTrue(writer.flush(until: .now() + .seconds(3)))
        }
        XCTAssertEqual(attempts.withLock { $0 }, 2)
    }

    func testBlockedDiskOnlyKeepsNewestPendingLayoutAndFlushHasADeadline() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let writes = OSAllocatedUnfairLock(initialState: [String]())
        let writer = LayoutWriter { snapshot, _ in
            let name = snapshot.monitors[0].visibleWorkspace
            if name == "work" {
                started.signal()
                _ = release.wait(timeout: .now() + .seconds(5))
            }
            writes.withLock { $0.append(name) }
        }
        writer.submit(layout, to: url)
        XCTAssertEqual(started.wait(timeout: .now() + .seconds(3)), .success)
        var latest = layout
        for n in 1 ... 100 {
            latest.monitors[0].visibleWorkspace = String(n)
            writer.submit(latest, to: url)
        }
        XCTAssertFalse(writer.flush(until: .now()))
        release.signal()
        XCTAssertTrue(writer.flush(until: .now() + .seconds(3)))
        XCTAssertEqual(writes.withLock { $0 }, ["work", "100"])
    }

    func testReturnToPreviouslySavedLayoutWhileAnotherWriteIsRunning() {
        let started = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let writes = OSAllocatedUnfairLock(initialState: [String]())
        let writer = LayoutWriter { snapshot, _ in
            let name = snapshot.monitors[0].visibleWorkspace
            if name == "other" {
                started.signal()
                _ = release.wait(timeout: .now() + .seconds(5))
            }
            writes.withLock { $0.append(name) }
        }
        writer.submit(layout, to: url)
        XCTAssertTrue(writer.flush(until: .now() + .seconds(3)))
        var other = layout
        other.monitors[0].visibleWorkspace = "other"
        writer.submit(other, to: url)
        XCTAssertEqual(started.wait(timeout: .now() + .seconds(3)), .success)
        writer.submit(layout, to: url)
        release.signal()
        XCTAssertTrue(writer.flush(until: .now() + .seconds(3)))
        XCTAssertEqual(writes.withLock { $0 }, ["work", "other", "work"])
    }

    func testEncodingFailureKeepsGoodFileAndLatestValidSnapshotSurvives() throws {
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = LayoutWriter()
        writer.submit(layout, to: url)
        XCTAssertTrue(writer.flush(until: .now() + .seconds(3)))
        let initial = try Data(contentsOf: url)
        var next = layout
        next.monitors[0].topLeftX = .nan
        writer.submit(next, to: url)
        XCTAssertTrue(writer.flush(until: .now() + .seconds(3)))
        XCTAssertEqual(try Data(contentsOf: url), initial)
        for step in 1 ... 100 {
            next.monitors[0].topLeftX = Double(step)
            writer.submit(next, to: url)
        }
        XCTAssertTrue(writer.flush(until: .now() + .seconds(3)))
        XCTAssertEqual(try JSONDecoder().decode(PersistedLayout.self, from: Data(contentsOf: url)), next)
    }

    func testLateArrivalMatchesProcessIncarnationAndCanBeClaimedOnce() {
        var state = LayoutRecovery(layout)
        _ = state.beginRestore()
        _ = state.finishRestore([])
        var other = id
        other.launchedAtMillis = 31
        XCTAssertEqual(state.detect(81, identity: other, canPlaceLate: true), .newWindow)
        let placement = PendingPlacement(workspace: "work", isFloating: false, singleWindowWidthAdjustment: 75, floatingFrame: nil)
        XCTAssertEqual(state.detect(82, identity: id, canPlaceLate: true), .late(placement))
        XCTAssertEqual(state.detect(83, identity: id, canPlaceLate: true), .newWindow)
    }
}
