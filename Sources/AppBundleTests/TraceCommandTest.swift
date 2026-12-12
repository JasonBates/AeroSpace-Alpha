@testable import AppBundle
import Common
import XCTest

@MainActor
final class TraceCommandTest: XCTestCase {
    private func read(_ action: String) async throws -> WindowTrace.Snapshot {
        let args = ["debug-windows", "--trace", action]
        let command = try XCTUnwrap(parseCommand(args).cmdOrNil)
        let request = ClientRequest(args: args, stdin: "", windowId: nil, workspace: nil)
        let result = try await runSocketCommand(command, request, .forceRun)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertNil(activeRefreshTask)
        let json = result.stdout
        XCTAssertFalse(json.contains("private-project"))
        return try JSONDecoder().decode(WindowTrace.Snapshot.self, from: Data(json.utf8))
    }

    func testTraceReturnsMonotonicTimesAndActualDimensions() async throws {
        defer { WindowTrace.clear() }
        _ = try await read("start")
        let frame = WindowTrace.begin(.frame, 101, reason: .resize, requested: .init(nil, CGSize(width: 610, height: 430)))
        frame?.finish(.accepted, observed: .init(nil, CGSize(width: 700, height: 430)))
        WindowTrace.focusChanged(from: 101, to: 102)
        let result = try await read("stop")
        let resize = try XCTUnwrap(result.events.first)
        let focus = try XCTUnwrap(result.events.last)
        XCTAssertEqual(resize.requested?.width, 610)
        XCTAssertEqual(resize.observed?.width, 700)
        XCTAssertEqual(resize.observed?.height, 430)
        XCTAssertEqual(focus.operation, .focus)
        XCTAssertLessThanOrEqual(resize.elapsedMs, focus.elapsedMs)
    }

    func testTraceCannotStartAnInteractiveRecordingByMistake() {
        for suffix in ["--trace", "--trace save", "--trace show --health", "--window-id 1 --trace stop", "--trace start foo"] {
            XCTAssertNotNil(parseCommand("debug-windows " + suffix).errorOrNil, suffix)
        }
    }

    func testTraceExplainsWhyNativeFocusWasIgnored() async throws {
        setUpWorkspacesForTests()
        workspaceFocusHold = nil
        updateFocusCache(nil)
        defer {
            WindowTrace.clear()
            workspaceFocusHold = nil
            updateFocusCache(nil)
        }
        let work = globalFocus.workspace
        let here = TestWindow.new(id: 81, parent: work.rootTilingContainer)
        let parked = TestWindow.new(id: 82, parent: Workspace.get(byName: "private-project").rootTilingContainer)
        XCTAssertTrue(here.focusWindow())
        workspaceFocusHold = WorkspaceFocusHold(workspaceName: work.name, since: .now)
        WindowTrace.start()
        updateFocusCache(parked)
        workspaceFocusHold = nil
        updateFocusCache(parked)
        let events = try await read("stop").events
        XCTAssertEqual(events.map(\.operation), [.keepWorkspace, .ignoreParkedFocus])
        XCTAssertTrue(events.allSatisfy { $0.windowId == parked.windowId && $0.outcome == .skipped })
        XCTAssertTrue(globalFocus.windowOrNil === here)
    }

    func testTraceOnlyCapturesFocusWhileRecording() async throws {
        setUpWorkspacesForTests()
        defer { WindowTrace.clear() }
        let first = TestWindow.new(id: 21, parent: globalFocus.workspace.rootTilingContainer)
        let other = Workspace.get(byName: "private-project")
        let second = TestWindow.new(id: 22, parent: other.floatingWindowsContainer)
        XCTAssertTrue(first.focusWindow())
        let start = try await read("start")
        XCTAssertTrue(start.recording)
        XCTAssertTrue(start.events.isEmpty)
        XCTAssertTrue(second.focusWindow())
        let showing = try await read("show")
        XCTAssertTrue(showing.recording)
        XCTAssertEqual(showing.events.count, 1)
        let stop = try await read("stop")
        XCTAssertFalse(stop.recording)
        XCTAssertTrue(first.focusWindow())
        let frozen = try await read("show")
        XCTAssertEqual(frozen.events.count, 1)
        let clear = try await read("clear")
        XCTAssertFalse(clear.recording)
        XCTAssertTrue(clear.events.isEmpty)
        XCTAssertEqual(clear.dropped, 0)
    }
}
