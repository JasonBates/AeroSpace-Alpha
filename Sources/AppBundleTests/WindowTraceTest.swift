@testable import AppBundle
import Common
import XCTest

@MainActor
final class WindowTraceTest: XCTestCase {
    override func setUp() async throws {
        WindowTrace.clear()
    }

    override func tearDown() async throws {
        WindowTrace.clear()
    }

    func testOptInAndFrozenSnapshot() {
        XCTAssertNil(WindowTrace.begin(.frame, 1))
        WindowTrace.focusChanged(from: 1, to: 2)
        XCTAssertTrue(WindowTrace.snapshot().events.isEmpty)
        WindowTrace.start()
        let delayed = WindowTrace.begin(.readFrame, 3)
        WindowTrace.stop()
        delayed?.finish(.observed)
        XCTAssertNil(WindowTrace.begin(.readFrame, 4))
        let frozen = WindowTrace.snapshot()
        XCTAssertFalse(frozen.recording)
        XCTAssertEqual(frozen.events.map(\.outcome), [.pending])
        WindowTrace.clear()
        XCTAssertTrue(WindowTrace.snapshot().events.isEmpty)
    }

    func testOldRepliesCannotChangeNewRecordingOrAlreadyCompletedEntry() {
        WindowTrace.start()
        let old = WindowTrace.begin(.frame, 1)
        WindowTrace.start()
        let newer = WindowTrace.begin(.frame, 1)
        old?.finish(.accepted)
        XCTAssertEqual(WindowTrace.snapshot().events.first?.outcome, .pending)
        newer?.finish(.timeout)
        newer?.finish(.accepted)
        XCTAssertEqual(WindowTrace.snapshot().events.map(\.outcome), [.timeout])
        WindowTrace.clear()
        newer?.finish(.accepted)
        XCTAssertFalse(WindowTrace.snapshot().recording)
        XCTAssertTrue(WindowTrace.snapshot().events.isEmpty)
    }

    func testRingWrapPreservesOrderAndIgnoresEvictedReceipts() {
        WindowTrace.start()
        let oldest = WindowTrace.begin(.frame, 1)
        for _ in 1 ..< WindowTrace.capacity * 2 + 1 {
            _ = WindowTrace.begin(.nativeFocus, 2)
        }
        oldest?.finish(.accepted)
        let snapshot = WindowTrace.snapshot()
        XCTAssertEqual(snapshot.events.count, 256)
        XCTAssertEqual(snapshot.dropped, 257)
        XCTAssertEqual(snapshot.events.map(\.sequence), Array(258 ... 513))
        XCTAssertTrue(snapshot.events.allSatisfy { $0.outcome == .pending })
    }

    func testConcurrentWorkerCompletionsKeepOnlyNewestRequests() {
        WindowTrace.start()
        DispatchQueue.concurrentPerform(iterations: 1000) { i in
            let receipt = WindowTrace.begin(.close, OpaqueWindowId(UInt64(i)))
            receipt?.finish(.accepted)
        }
        let result = WindowTrace.snapshot()
        XCTAssertEqual(result.dropped, 744)
        XCTAssertEqual(result.events.map(\.sequence), Array(745 ... 1000))
        XCTAssertTrue(result.events.allSatisfy { $0.outcome == .accepted })
    }

    func testSourceNeverIncludesNotificationDetailsOrCommandArguments() throws {
        WindowTrace.start()
        let secret = "private title and command parameters"
        $refreshSessionEvent.withValue(.socketServer(ExecAndForgetCmdArgs(bashScript: secret))) {
            WindowTrace.focusChanged(from: 1, to: 2)
            WindowTrace.focusChanged(from: 2, to: 2)
        }
        $refreshSessionEvent.withValue(.ax(secret)) {
            WindowTrace.focusChanged(from: 2, to: nil)
        }
        $refreshSessionEvent.withValue(.globalObserver(secret)) {
            WindowTrace.focusChanged(from: nil, to: 3)
        }
        let snapshot = WindowTrace.snapshot()
        XCTAssertEqual(snapshot.events.map(\.source), ["exec-and-forget", "accessibility", "system"])
        XCTAssertEqual(snapshot.events.map(\.fromWindowId), [1, 2, nil])
        XCTAssertEqual(snapshot.events.map(\.windowId), [2, nil, 3])
        let encoded = try JSONEncoder().encode(snapshot)
        XCTAssertFalse(String(decoding: encoded, as: UTF8.self).contains(secret))
    }

    func testRequestedAndObservedGeometryStaySeparateAndNonFiniteValuesAreOmitted() throws {
        WindowTrace.start()
        let requested = WindowTrace.Geometry(Point(x: -30, y: 70), CGSize(width: 520, height: 370))
        let observed = WindowTrace.Geometry(nil, CGSize(width: 600, height: 370))
        let trace = WindowTrace.begin(.frame, 7, reason: .tile, requested: requested)
        trace?.finish(.accepted, observed: observed)
        let reply = WindowTrace.begin(.readFrame, 7)
        reply?.finish(.observed, observed: .init(Point(x: .infinity, y: .nan), nil))
        let encoded = try JSONEncoder().encode(WindowTrace.snapshot())
        let events = try JSONDecoder().decode(WindowTrace.Snapshot.self, from: encoded).events
        XCTAssertEqual(events.first?.requested, requested)
        XCTAssertEqual(events.first?.observed, observed)
        XCTAssertEqual(events.first?.reason, .tile)
        XCTAssertNil(events.last?.observed?.x)
        XCTAssertNil(events.last?.observed?.y)
    }

    func testOnlyTheRetryOfTheSameTargetIsMarkedRetry() {
        setUpWorkspacesForTests()
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.rootTilingContainer)
        window.rejectAxFrameChangesForTest = true
        let target = Rect(topLeftX: 1, topLeftY: 2, width: 300, height: 400)
        window.applyTiledFrame(target)
        window.applyTiledFrame(target)
        window.applyTiledFrame(target)
        window.applyTiledFrame(Rect(topLeftX: 1, topLeftY: 3, width: 300, height: 400))
        XCTAssertEqual(window.frameReasons, [.tile, .retry, .tile])
    }

    func testFrameResultRequiresPositionAndLastSizeButAllowsInitialRefusal() {
        XCTAssertEqual(frameWriteOutcome(position: .succ(()), sizeWrites: [.fail, .succ(())]), .accepted)
        XCTAssertEqual(frameWriteOutcome(position: .succ(()), sizeWrites: [.timeout, .succ(())]), .accepted)
        XCTAssertEqual(frameWriteOutcome(position: .timeout, sizeWrites: [.succ(())]), .timeout)
        XCTAssertEqual(frameWriteOutcome(position: .fail, sizeWrites: [.succ(())]), .rejected)
        XCTAssertEqual(frameWriteOutcome(position: .succ(()), sizeWrites: [.succ(()), .timeout]), .timeout)
        XCTAssertEqual(frameWriteOutcome(position: nil, sizeWrites: [.fail]), .rejected)
        XCTAssertEqual(frameWriteOutcome(position: .succ(()), sizeWrites: []), .accepted)
    }
}
