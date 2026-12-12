@testable import AppBundle
import Common
import XCTest

@MainActor
final class TraceCommandTest: XCTestCase {
    private struct Reading: Decodable {
        struct Entry: Decodable {}
        let recording: Bool
        let dropped: Int
        let events: [Entry]
    }

    private func read(_ action: String) async throws -> Reading {
        let args = ["debug-windows", "--trace", action]
        let command = try XCTUnwrap(parseCommand(args).cmdOrNil)
        let request = ClientRequest(args: args, stdin: "", windowId: nil, workspace: nil)
        let result = try await runSocketCommand(command, request, .forceRun)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertNil(activeRefreshTask)
        let json = result.stdout
        XCTAssertFalse(json.contains("private-project"))
        return try JSONDecoder().decode(Reading.self, from: Data(json.utf8))
    }

    func testTraceCannotStartAnInteractiveRecordingByMistake() {
        for suffix in ["--trace", "--trace save", "--trace show --health", "--window-id 1 --trace stop", "--trace start foo"] {
            XCTAssertNotNil(parseCommand("debug-windows " + suffix).errorOrNil, suffix)
        }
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
