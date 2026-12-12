@testable import AppBundle
import Common
import XCTest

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
        state.saveIfChanged(layout) { _ in XCTFail("An initial refresh overwrote the stored tree") }
        XCTAssertEqual(state.detect(51, identity: id, canPlaceLate: true), .awaitingRestore)
        XCTAssertEqual(state.beginRestore(), layout)
        state.saveIfChanged(layout) { _ in XCTFail("A partial restoration overwrote the stored tree") }
        XCTAssertEqual(state.finishRestore([id]), [51])
        XCTAssertNil(state.beginRestore())
        XCTAssertEqual(state.detect(52, identity: id, canPlaceLate: true), .newWindow)
        var writes = 0
        state.saveIfChanged(layout) { _ in writes += 1 }
        state.saveIfChanged(layout) { _ in writes += 1 }
        XCTAssertEqual(writes, 1)
    }

    func testSaveFailureLeavesNextAttemptArmed() {
        struct Failure: Error {}
        var state = LayoutRecovery()
        XCTAssertNil(state.beginRestore())
        XCTAssertTrue(state.finishRestore([]).isEmpty)
        XCTAssertThrowsError(try state.saveIfChanged(layout) { _ in throw Failure() })
        var saved: PersistedLayout?
        state.saveIfChanged(layout) { saved = $0 }
        XCTAssertEqual(saved, layout)
        state.saveIfChanged(PersistedLayout(monitors: [])) { _ in XCTFail("Empty layout saved") }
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
