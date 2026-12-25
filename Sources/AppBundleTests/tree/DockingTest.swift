@testable import AppBundle
import Common
import OrderedCollections
import XCTest

/// Alpha issue 6: a laptop docks to a display that becomes the main one. Only A, S and D are pinned.
@MainActor
final class DockingTest: XCTestCase {
    private let unpinned = ["1", "2", "3", "Q", "W", "E"]
    private let pinned = ["A", "S", "D"]
    private let undocked = DockingMonitor(id: 1, uuid: "laptop", rect: Rect(topLeftX: 0, topLeftY: 0, width: 1512, height: 982))
    private let laptop = DockingMonitor(id: 1, uuid: "laptop", rect: Rect(topLeftX: -1512, topLeftY: 400, width: 1512, height: 982))
    private let external = DockingMonitor(id: 2, uuid: "external", rect: Rect(topLeftX: 0, topLeftY: 0, width: 2560, height: 1440))

    override func setUp() async throws {
        setUpWorkspacesForTests()
        config.persistentWorkspaces = OrderedSet(unpinned + pinned)
        for name in pinned { config.workspaceToMonitorForceAssignment[name] = [.secondary, .main] }
    }

    private func names(on monitor: DockingMonitor) -> [String] {
        Workspace.all.filter { (unpinned + pinned).contains($0.name) && $0.workspaceMonitorInfo.rect == monitor.rect }.map(\.name)
    }

    private func change(to monitors: [MonitorInfo]) async {
        monitorInfosForTests = monitors
        await refreshModel_nonCancellable()
        gcMonitors()
        await refreshModel_nonCancellable()
    }

    func testStartedUndockedThenDocked() async {
        await change(to: [undocked])
        XCTAssertTrue(Workspace.get(byName: "1").focusWorkspace())
        await change(to: [external, laptop])
        XCTAssertEqual(Set(names(on: external)), Set(unpinned))
        XCTAssertEqual(Set(names(on: laptop)), Set(pinned))
    }

    func testRedockedWithoutTouchingAnything() async {
        await change(to: [external, laptop])
        for name in unpinned { XCTAssertTrue(external.setVisibleWorkspace(Workspace.get(byName: name))) }
        await change(to: [undocked])
        await change(to: [external, laptop])
        XCTAssertEqual(Set(names(on: external)), Set(unpinned))
    }

    func testRedockedAfterUsingWorkspacesUndocked() async {
        await change(to: [external, laptop])
        for name in unpinned { XCTAssertTrue(external.setVisibleWorkspace(Workspace.get(byName: name))) }
        await change(to: [undocked])
        for name in unpinned { XCTAssertTrue(Workspace.get(byName: name).focusWorkspace()) }
        await change(to: [external, laptop])
        XCTAssertEqual(Set(names(on: external)), Set(unpinned))
    }

    /// Going on to a different desk: the home display never comes back
    func testDockedToAnotherExternal() async {
        await change(to: [external, laptop])
        for name in unpinned { XCTAssertTrue(external.setVisibleWorkspace(Workspace.get(byName: name))) }
        await change(to: [undocked])
        let other = DockingMonitor(id: 2, uuid: "other", rect: external.rect)
        await change(to: [other, laptop])
        XCTAssertEqual(Set(names(on: other)), Set(unpinned))
    }

    func testFocusedWorkspaceStaysVisibleOnTheNewMainDisplay() async {
        await change(to: [undocked])
        let window = TestWindow.new(id: 1, parent: Workspace.get(byName: "Q").rootTilingContainer)
        XCTAssertTrue(window.focusWindow())
        await change(to: [external, laptop])
        XCTAssertTrue(external.visibleWorkspace === Workspace.get(byName: "Q"))
        XCTAssertTrue(globalFocus.windowOrNil === window)
        XCTAssertTrue(pinned.contains(laptop.visibleWorkspace.name))
    }

    /// A workspace the user moved to the laptop while docked belongs there, even if they use it undocked
    func testWorkspacePutOnTheLaptopStaysThere() async {
        await change(to: [external, laptop])
        XCTAssertTrue(laptop.setVisibleWorkspace(Workspace.get(byName: "3")))
        await change(to: [undocked])
        for name in unpinned { XCTAssertTrue(Workspace.get(byName: name).focusWorkspace()) }
        await change(to: [external, laptop])
        XCTAssertEqual(Set(names(on: laptop)), Set(pinned + ["3"]))
        XCTAssertEqual(Set(names(on: external)), Set(unpinned).subtracting(["3"]))
    }

    /// macOS adds the display beside the laptop first, then makes it the main one
    func testDockedInTwoSteps() async {
        await change(to: [undocked])
        await change(to: [undocked, DockingMonitor(id: 2, uuid: "external", rect: Rect(topLeftX: 1512, topLeftY: 0, width: 2560, height: 1440))])
        await change(to: [external, laptop])
        XCTAssertEqual(Set(names(on: external)), Set(unpinned))
    }
}

private struct DockingMonitor: MonitorInfo {
    let id: Int
    let uuid: String
    let rect: Rect
    var monitorAppKitNsScreenScreensId: Int { id }
    var name: String { uuid }
    var visibleRect: Rect { rect }
    var isMain: Bool { rect.topLeftX == 0 && rect.topLeftY == 0 }
    var displayUUID: String? { uuid }
    var width: CGFloat { rect.width }
    var height: CGFloat { rect.height }
}
