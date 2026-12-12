@testable import AppBundle
import AppKit
import Common
import XCTest

/// Copied into AppBundleTests only for a benchmark run. Include command parsing,
/// model updates, layout and LifecycleScenario checks. All displays and apps are simulated.
@MainActor
final class WorkflowBenchmark: XCTestCase {
    func testWorkAndPlanning() async throws {
        setUpWorkspacesForTests()
        config.automaticallyUnhideMacosHiddenApps = true
        config.adaptiveLayout.enabled = .constant(false)
        let day = LifecycleScenario(monitors: lifecycleMonitors(2))
        let work = Workspace.get(byName: "work")
        let planning = Workspace.get(byName: "planning")
        let media = Workspace.get(byName: "media")
        XCTAssertTrue(day.monitors[0].setVisibleWorkspace(work))
        XCTAssertTrue(day.monitors[1].setVisibleWorkspace(planning))

        func open(_ role: String, on workspace: Workspace) -> TestWindow {
            let app = TestApp(pid: Int32(700 + day.windows.count), bundleId: "test.\(role)")
            return day.open(in: workspace.rootTilingContainer, app: app)
        }
        _ = open("research", on: work)
        let editor = open("editor", on: work)
        _ = open("notes", on: work)
        _ = open("calendar", on: planning)
        let tasks = open("tasks", on: planning)
        _ = open("reference", on: planning)
        let player = open("player", on: media)
        try await day.command("focus --window-id \(tasks.windowId)")
        try await day.command("focus --window-id \(editor.windowId)")
        try await day.command("layout --root tiles horizontal")
        let original = try await day.frames(day.windows)
        let width = try await day.frames([editor])[0].width

        // Discard the first five pairs, then alternate the two jobs from the same layout.
        for iteration in -5 ..< 60 {
            let start = DispatchTime.now().uptimeNanoseconds
            try await day.command("summon-workspace media")
            XCTAssertTrue(globalFocus.windowOrNil === player, day.context)
            try await day.command("workspace planning")
            XCTAssertTrue(globalFocus.windowOrNil === tasks, day.context)
            try await day.command("workspace media")
            XCTAssertTrue(globalFocus.windowOrNil === player, day.context)
            try await day.command("workspace work")
            let visit = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertTrue(globalFocus.windowOrNil === editor, day.context)
            XCTAssertTrue(day.monitors[0].visibleWorkspace === work, day.context)
            XCTAssertTrue(day.monitors[1].visibleWorkspace === planning, day.context)
            try await day.assertFrames(day.windows, equalTo: original)

            let resizeStart = DispatchTime.now().uptimeNanoseconds
            try await day.command("resize width +100")
            let expanded = try await day.frames([editor])[0].width
            try await day.command("resize width -100")
            let resize = DispatchTime.now().uptimeNanoseconds - resizeStart
            XCTAssertEqual(expanded, width + 100, accuracy: 0.001, day.context)
            XCTAssertTrue(globalFocus.windowOrNil === editor, day.context)
            try await day.assertFrames(day.windows, equalTo: original)
            if iteration >= 0 {
                print("AERO_BENCH scratch_round_trip \(visit)")
                print("AERO_BENCH resize_round_trip \(resize)")
            }
        }
    }
}
