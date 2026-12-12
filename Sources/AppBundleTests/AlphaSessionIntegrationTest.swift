@testable import AppBundle
import Common
import XCTest

/// Replays competing input through the real coordinator and layout engine. Only macOS windows
/// and monitors are substituted. No sleeps or hardware are required to force the overlap.
@MainActor
final class AlphaSessionIntegrationTest: XCTestCase {
    func testLatestLayoutFollowsQueuedWorkspaceVisitsAndFocusMode() async throws {
        setUpWorkspacesForTests()
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let work = Workspace.get(byName: "private-work")
        let planning = Workspace.get(byName: "private-planning")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(work))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(planning))
        let editor = day.open(in: work.rootTilingContainer)
        let notes = day.open(in: work.rootTilingContainer)
        let calendar = day.open(in: planning.rootTilingContainer)
        try await day.command("focus --window-id \(editor.windowId)")
        let original = try XCTUnwrap(editor.lastAppliedLayoutPhysicalRect)
        let scheduler = DesktopSessionCoordinator()
        var completed: [Int] = []
        var finalLayouts = 0
        let commands = [
            "focus --window-id \(notes.windowId)",
            "focus-mode",
            "focus-mode",
            "summon-workspace --when-visible focus private-planning",
            "focus --window-id \(editor.windowId)",
        ]
        WindowTrace.start()
        defer { WindowTrace.clear() }
        var pending: [Task<Void, any Error>] = []
        try await scheduler.runInteractive {
            for (index, command) in commands.enumerated() {
                var queued = false
                pending.append(Task.startUnstructured { @MainActor in
                    queued = true
                    try await scheduler.runInteractive {
                        XCTAssertEqual(completed.count, index)
                        let event = RefreshSessionEvent.socketServer(parseCommand(command.split(separator: " ").map(String.init)).cmdOrDie.args)
                        try await $refreshSessionEvent.withValue(event) { try await day.command(command) }
                        if index == 3 { XCTAssertTrue(globalFocus.windowOrNil === calendar) }
                        completed.append(index)
                        scheduler.schedule(.event) {
                            XCTAssertEqual(completed.count, commands.count)
                            do { try await work.layoutWorkspace() } catch { XCTFail("\(error)") }
                            finalLayouts += 1
                        }
                        for _ in 0 ..< 20 { scheduler.schedule(.retry) { XCTFail("Retry displaced the final refresh") } }
                    }
                })
                while !queued { await Task.yield() }
            }
            XCTAssertTrue(completed.isEmpty)
        }
        for task in pending { try await task.value }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(completed, Array(commands.indices))
        XCTAssertEqual(finalLayouts, 1)
        XCTAssertFalse(FocusMode.shared.isActive)
        XCTAssertEqual(editor.lastAppliedLayoutPhysicalRect, original)
        XCTAssertTrue(globalFocus.windowOrNil === editor)
        XCTAssertTrue(day.monitors[0].visibleWorkspace === work)
        XCTAssertTrue(day.monitors[1].visibleWorkspace === planning)
        let focus = WindowTrace.snapshot().events.filter { $0.operation == .focus }
        XCTAssertTrue(focus.contains { $0.windowId == calendar.windowId && $0.source == "summon-workspace" })
        XCTAssertEqual(focus.last?.windowId, editor.windowId)
    }
}
