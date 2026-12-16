@testable import AppBundle
import Common
import Testing
import XCTest

@MainActor
final class WindowManagementSafetyTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        activeMode = mainModeId
    }

    func testUnknownModeKeepsBindingsAndReturnsFailure() async {
        config.modes["service"] = .zero
        defer { activeMode = mainModeId }
        let valid = await parseCommand("mode service").cmdOrDie.run(.defaultEnv, .emptyStdin)
        XCTAssertEqual(valid.exitCode.rawValue, 0)
        XCTAssertEqual(activeMode, "service")

        let invalid = await parseCommand("mode servcie").cmdOrDie.run(.defaultEnv, .emptyStdin)
        XCTAssertNotEqual(invalid.exitCode.rawValue, 0)
        XCTAssertTrue(invalid.stderr.joined().contains("servcie"))
        XCTAssertEqual(activeMode, "service")
    }

    func testReloadPreservesExistingModeFallsBackForMissingModeAndKeepsDisabledState() {
        config.modes["service"] = .zero
        XCTAssertEqual(config.modeAfterReload("service"), "service")
        config.modes["service"] = nil
        XCTAssertEqual(config.modeAfterReload("service"), mainModeId)
        XCTAssertNil(config.modeAfterReload(nil))
    }

    func testReadOnlyRejectsCloseAndQuitBeforeAccessingNativeApp() async {
        let window = TestWindow.new(id: 1, parent: globalFocus.workspace.rootTilingContainer)
        assertTrue(window.focusWindow())
        for quit in [false, true] {
            var args = CloseCmdArgs(rawArgs: [])
            args.quitIfLastWindow = quit
            let io = CmdIoImpl(stdin: .emptyStdin)
            let result = await CloseCommand(args: args).run(.defaultEnv, io, server: ServerArgs(isReadOnly: true))
            XCTAssertNotEqual(result.rawValue, 0)
            XCTAssertTrue(io.stderr.joined().contains("read-only"))
            XCTAssertTrue(window.isBound)
        }
    }

    func testTerminationSkipsPopupsButRestoresTiledFloatingAndUnboundWindows() {
        let workspace = globalFocus.workspace
        let popup = TestWindow.new(id: 1, parent: macosPopupWindowsContainer)
        defer { popup.unbindFromParent() }
        let tiled = TestWindow.new(id: 2, parent: workspace.rootTilingContainer)
        let floating = TestWindow.new(id: 3, parent: workspace.floatingWindowsContainer)
        let unbound = TestWindow.new(id: 4, parent: workspace.rootTilingContainer)
        unbound.unbindFromParent()

        let windows = windowsToRestoreOnTermination([popup, tiled, floating, unbound])
        XCTAssertEqual(windows, [tiled, floating, unbound])
    }

    func testTerminationRestoresInGlobalCoordinates() {
        let size = CGSize(width: 800, height: 600)
        let right = Rect(topLeftX: 1920, topLeftY: 25, width: 1920, height: 1000)
        let left = Rect(topLeftX: -1920, topLeftY: -200, width: 1920, height: 1000)
        XCTAssertEqual(centeredWindowOrigin(size: size, in: right), Point(x: 2480, y: 225))
        XCTAssertEqual(centeredWindowOrigin(size: size, in: left), Point(x: -1360, y: 0))
    }

    func testTerminationWaitDoesNotBlockOnUnresponsiveWorker() {
        let result = CompletableFuture<Int>()
        XCTAssertNil(result.blockingGet(until: .now()))
        result.complete(42)
        XCTAssertEqual(result.blockingGet(until: .now()), 42)
    }

    func testTerminationSkipsOnlyAppsWhoseWorkerTimedOut() {
        var reads: [Int32] = []
        var writes: [Int32] = []
        // Each entry represents a window of the given app. App 1 stalls on read, app 2 on write.
        restoreWindowsForTermination(
            [1, 1, 1, 2, 3, 2, 1, 3] as [Int32],
            until: .distantFuture,
            pid: { $0 },
            readRect: { pid in
                reads.append(pid)
                return pid == 1 ? .timeout : .res(nil)
            },
        ) { pid, rect in
            XCTAssertNil(rect) // Completed without a rect, so the main-monitor fallback is still available.
            writes.append(pid)
            return pid == 2 ? .timeout : .res(())
        }
        XCTAssertEqual(reads, [1, 2, 3, 3])
        XCTAssertEqual(writes, [2, 3, 3])
    }

    func testTerminationStopsAtOverallDeadline() {
        restoreWindowsForTermination(
            [1],
            until: .now(),
            pid: { _ in 1 },
            readRect: { _ in
                XCTFail("Should not read after the shutdown deadline")
                return .res(nil)
            },
        ) { _, _ in
            XCTFail("Should not write after the shutdown deadline")
            return .res(())
        }
    }

    func testTerminationAcceptsMissingWindow() {
        let result = CompletableFuture<Int?>()
        result.complete(nil)
        guard case .some(.none) = result.blockingGet(until: .now()) else {
            return XCTFail("A missing window should complete immediately with nil, without hitting the deadline")
        }
    }
}
