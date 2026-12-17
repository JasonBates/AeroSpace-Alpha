@testable import AppBundle
import Common
import XCTest

@MainActor
final class DesktopSessionCoordinatorTest: XCTestCase {
    func testEventBurstWaitsForCleanupAndRunsOnlyTheLatestEvent() async {
        let scheduler = DesktopSessionCoordinator()
        var trace: [Int] = []
        scheduler.schedule(.event) {
            trace.append(0)
            for index in 1 ... 100 {
                scheduler.schedule(.event) { trace.append(index) }
            }
            scheduler.schedule(.retry) { XCTFail("A retry replaced a pending event") }
            XCTAssertTrue(Task.isCancelled)
            await Task.yield()
            trace.append(-1)
        }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(trace, [0, -1, 100])
    }

    func testRetriesShareOneSuccessorWithoutInterruptingLayout() async {
        let scheduler = DesktopSessionCoordinator()
        var trace: [String] = []
        scheduler.schedule(.event) {
            for _ in 0 ..< 100 {
                scheduler.schedule(.retry) { trace.append("retry") }
            }
            await Task.yield()
            XCTAssertFalse(Task.isCancelled)
            trace.append("layout")
        }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(trace, ["layout", "retry"])
    }

    func testSupersededBeforeStartDoesNotTouchTheTree() async {
        let scheduler = DesktopSessionCoordinator()
        var calls = 0
        scheduler.schedule(.event) { XCTFail("Superseded refresh ran") }
        scheduler.schedule(.event) { calls += 1 }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(calls, 1)
    }

    func testConsecutiveBurstsOfEventsAndRetries() async {
        let scheduler = DesktopSessionCoordinator()
        var running = 0
        var delivered: [Int] = []
        var cancelled = 0
        for round in 0 ..< 250 {
            scheduler.schedule(.event) {
                running += 1
                defer { running -= 1 }
                XCTAssertEqual(running, 1)
                for index in 0 ..< 100 {
                    scheduler.schedule(.event) {
                        XCTAssertEqual(running, 0)
                        XCTAssertFalse(Task.isCancelled)
                        delivered.append(round * 100 + index)
                    }
                    scheduler.schedule(.retry) { XCTFail("Retry displaced an event") }
                    if index % 10 == 0 { await Task.yield() }
                }
                if Task.isCancelled { cancelled += 1 }
            }
            while let active = scheduler.active { await active.value }
        }
        XCTAssertEqual(cancelled, 250)
        XCTAssertEqual(delivered, (0 ..< 250).map { $0 * 100 + 99 })
    }

    func testCommandWaitsForCancelledRefreshToUnwindAndReplacesItsRetry() async throws {
        let scheduler = DesktopSessionCoordinator()
        var trace: [String] = []
        scheduler.schedule(.event) {
            trace.append("start")
            while !Task.isCancelled { await Task.yield() }
            scheduler.schedule(.retry) { XCTFail("A retry overtook a command") }
            await Task.yield()
            trace.append("cleanup")
        }
        while trace.isEmpty { await Task.yield() }
        let answer = try await scheduler.runInteractive {
            trace.append("command")
            scheduler.schedule(.event) { trace.append("refresh") }
            await Task.yield()
            return 42
        }
        XCTAssertEqual(answer, 42)
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(trace, ["start", "cleanup", "command", "refresh"])
    }

    func testInteractiveSessionDoesNotLoseAnInterruptedRefreshOnFailure() async {
        let scheduler = DesktopSessionCoordinator()
        var delivered = 0
        scheduler.schedule(.event) { delivered += 1 }
        do {
            try await scheduler.runInteractive { throw CancellationError() }
            XCTFail("Unexpected success")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(delivered, 1)
    }

    func testStartupKeepsOwnershipAcrossSuspensionAndHandsOffInArrivalOrder() async throws {
        let scheduler = DesktopSessionCoordinator()
        var trace: [String] = []
        var workers: [Task<Void, any Error>] = []
        try await scheduler.runInteractive {
            trace.append("startup")
            for index in 1 ... 8 {
                var started = false
                workers.append(Task.startUnstructured { @MainActor in
                    started = true
                    try await scheduler.runInteractive {
                        trace.append("begin \(index)")
                        await Task.yield()
                        scheduler.schedule(.event) { trace.append("refresh \(index)") }
                        trace.append("end \(index)")
                    }
                })
                while !started { await Task.yield() }
                scheduler.schedule(.event) { XCTFail("A refresh interrupted startup") }
            }
            XCTAssertNil(scheduler.active)
            XCTAssertEqual(trace, ["startup"])
        }
        for worker in workers { try await worker.value }
        while let active = scheduler.active { await active.value }
        let expected = (1 ... 8).flatMap { ["begin \($0)", "end \($0)"] }
        XCTAssertEqual(trace, ["startup"] + expected + ["refresh 8"])
    }

    func testQueuedGestureCancellationIsPromptAndDoesNotRetainTheSlot() async throws {
        let scheduler = DesktopSessionCoordinator()
        try await scheduler.runInteractive {
            var started = false
            let gesture = Task.startUnstructured { @MainActor in
                started = true
                try await scheduler.runInteractive { XCTFail("Cancelled gesture ran") }
            }
            while !started { await Task.yield() }
            gesture.cancel()
            // The cancelled caller must be released even before startup returns.
            do {
                try await gesture.value
                XCTFail("Cancelled gesture succeeded")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
        let result = try await scheduler.runInteractive { "next" }
        XCTAssertEqual(result, "next")
    }

    func testCancellationDuringHandoffCannotStrandTheQueue() async throws {
        let scheduler = DesktopSessionCoordinator()
        var worker: Task<Void, any Error>?
        try await scheduler.runInteractive {
            var started = false
            worker = Task.startUnstructured { @MainActor in
                started = true
                try await scheduler.runInteractive { XCTFail("Cancelled handoff executed") }
            }
            while !started { await Task.yield() }
            worker?.cancel()
        }
        _ = await worker?.result
        let result = try await scheduler.runInteractive { "next" }
        XCTAssertEqual(result, "next")
    }

    func testWorkspaceReportsDoNotStartRefreshes() async throws {
        setUpWorkspacesForTests()
        let before = refreshTotals
        let name = globalFocus.workspace.name
        for args in [
            ["list-workspaces", "--all"],
            ["list-workspaces", "--monitor", "all", "--visible"],
            ["list-workspaces", "--all", "--count"],
            ["list-workspaces", "--all", "--json", "--format", "%{workspace} %{workspace-is-focused}"],
        ] {
            let command = try XCTUnwrap(parseCommand(args).cmdOrNil as? ListWorkspacesCommand)
            let io = CmdIoImpl(stdin: .emptyStdin)
            let code = command.run(.defaultEnv, io)
            let request = ClientRequest(args: args, stdin: "", windowId: nil, workspace: nil)
            let result = try await runSocketCommand(command, request, .forceRun)
            XCTAssertEqual(result.exitCode, code.rawValue)
            XCTAssertEqual(result.stdout, io.stdout.joined(separator: "\n"))
            XCTAssertEqual(result.stderr, io.stderr.joined(separator: "\n"))
            XCTAssertTrue(desktopSessions.isIdle)
        }
        XCTAssertEqual(globalFocus.workspace.name, name)
        XCTAssertEqual(refreshTotals, before)
    }

    func testWorkspaceReportWaitsForLayoutWithoutCancellingIt() async throws {
        setUpWorkspacesForTests()
        let args = ["list-workspaces", "--all"]
        let command = try XCTUnwrap(parseCommand(args).cmdOrNil)
        let request = ClientRequest(args: args, stdin: "", windowId: nil, workspace: nil)
        desktopSessions.schedule(.event) {
            await Task.yield()
            XCTAssertFalse(Task.isCancelled)
            TestWindow.new(id: 1, parent: Workspace.get(byName: "arrived").rootTilingContainer)
        }
        let result = try await runSocketCommand(command, request, .forceRun)
        XCTAssertTrue(result.stdout.split(separator: "\n").contains("arrived"))
        XCTAssertTrue(desktopSessions.isIdle)
    }

    func testBulkReportLetsASupersedingRefreshFinishWithoutStartingAnotherLayout() async throws {
        setUpWorkspacesForTests()
        let before = refreshTotals
        let args = ["list-workspaces", "--all"]
        let command = try XCTUnwrap(parseCommand(args).cmdOrNil)
        let request = ClientRequest(args: args, stdin: "", windowId: nil, workspace: nil)
        desktopSessions.schedule(.event) {
            desktopSessions.schedule(.event) {
                await Task.yield()
                XCTAssertFalse(Task.isCancelled)
                TestWindow.new(id: 1, parent: Workspace.get(byName: "replacement").rootTilingContainer)
            }
        }
        let result = try await runSocketCommand(command, request, .forceRun)
        XCTAssertTrue(result.stdout.split(separator: "\n").contains("replacement"))
        XCTAssertTrue(desktopSessions.isIdle)
        XCTAssertEqual(refreshTotals, before)
    }

    func testBulkReportsArrivingDuringACommandReadItsSettledReplacement() async throws {
        for args in [
            ["list-workspaces", "--all", "--json", "--format", "%{monitor-id} %{workspace} %{workspace-is-focused} %{workspace-is-visible}"],
            ["list-windows", "--all", "--json", "--format", "%{workspace} %{app-name} %{app-bundle-id} %{window-id}"],
        ] {
            setUpWorkspacesForTests()
            let before = refreshTotals
            let command = try XCTUnwrap(parseCommand(args).cmdOrNil)
            let request = ClientRequest(args: args, stdin: "", windowId: nil, workspace: nil)
            var answer: ServerAnswer?
            let reader = try await desktopSessions.runInteractive {
                var started = false
                let reader = Task.startUnstructured { @MainActor in
                    started = true
                    answer = try await runSocketCommand(command, request, .forceRun)
                }
                while !started { await Task.yield() }
                XCTAssertNil(answer)
                desktopSessions.schedule(.event) {
                    desktopSessions.schedule(.event) {
                        await Task.yield()
                        XCTAssertFalse(Task.isCancelled)
                        TestWindow.new(id: 1, parent: Workspace.get(byName: "settled").rootTilingContainer)
                    }
                }
                return reader
            }
            try await reader.value
            let result = try XCTUnwrap(answer)
            XCTAssertEqual(result.exitCode, 0)
            let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(result.stdout.utf8)) as? [[String: Any]])
            XCTAssertTrue(rows.contains { $0["workspace"] as? String == "settled" })
            XCTAssertTrue(desktopSessions.isIdle)
            XCTAssertEqual(refreshTotals, before)
        }
    }

    func testReportCancellationReleasesReaderWhileOwnerIsStillRunning() async throws {
        let scheduler = DesktopSessionCoordinator()
        try await scheduler.runInteractive {
            var started = false
            let reader = Task.startUnstructured { @MainActor in
                started = true
                try await scheduler.waitForReport()
                XCTFail("Cancelled report resumed normally")
            }
            while !started { await Task.yield() }
            reader.cancel()
            do {
                try await reader.value
                XCTFail("Cancelled report succeeded")
            } catch {
                XCTAssertTrue(error is CancellationError)
            }
        }
        try await scheduler.waitForReport()
        XCTAssertTrue(scheduler.isIdle)
    }

    func testHealthQuerySkipsDesktopSessionsAndCallbackExecution() async throws {
        let before = refreshTotals
        let command = try XCTUnwrap(parseCommand(["debug-windows", "--health"]).cmdOrNil)
        let request = ClientRequest(args: ["debug-windows", "--health"], stdin: "", windowId: nil, workspace: nil)
        let result = try await runSocketCommand(command, request, .forceRun)
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(try JSONDecoder().decode(RefreshRetryState.Totals.self, from: Data(result.stdout.utf8)), before)
        XCTAssertEqual(refreshTotals, before)
        XCTAssertNil(activeRefreshTask)
    }

    func testSettledBindingsIncludeParkedAndInvisibleWindowsAndRejectMissingRegistrations() {
        setUpWorkspacesForTests()
        let workspace = globalFocus.workspace
        let tile = TestWindow.new(id: 1, parent: workspace.rootTilingContainer)
        let hidden = TestWindow.new(id: 2, parent: workspace.floatingWindowsContainer)
        hidden.lifeStatus = .invisible
        let parked = TestWindow.new(id: 3, parent: macosMinimizedWindowsContainer)
        defer { parked.unbindFromParent() }
        let registered = [tile, hidden, parked]
        XCTAssertTrue(desktopBindingsAreConsistent(workspaces: [workspace], parked: [parked], registered: registered))
        XCTAssertFalse(desktopBindingsAreConsistent(workspaces: [workspace], parked: [parked], registered: [tile, parked]))
        XCTAssertFalse(desktopBindingsAreConsistent(workspaces: [workspace], parked: [parked, parked], registered: registered))
        XCTAssertFalse(desktopBindingsAreConsistent(workspaces: [workspace, workspace], parked: [parked], registered: registered))
        hidden.unbindFromParent()
        XCTAssertFalse(desktopBindingsAreConsistent(workspaces: [workspace], parked: [parked], registered: registered))
    }

    func testNestedShellMutationsCompleteInlineBeforeTheNextRefresh() async throws {
        setUpWorkspacesForTests()
        let scheduler = DesktopSessionCoordinator()
        var observed = ""
        try await scheduler.runInteractive {
            scheduler.schedule(.event) { observed = globalFocus.workspace.name }
            let cmd = parseCommand("eval 'workspace a && workspace b'").cmdOrDie
            let result = await cmd.run(.defaultEnv, .emptyStdin)
            XCTAssertEqual(result.exitCode.rawValue, 0)
            XCTAssertEqual(globalFocus.workspace.name, "b")
            XCTAssertTrue(observed.isEmpty)
        }
        while let active = scheduler.active { await active.value }
        XCTAssertEqual(observed, "b")
    }
}
