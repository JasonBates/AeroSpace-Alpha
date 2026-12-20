@testable import AppBundle
import Common
import XCTest

@MainActor
final class PerformancePolicyTest: XCTestCase {
    override func setUp() async throws {
        setUpWorkspacesForTests()
        workspaceFocusHold = nil
        updateFocusCache(nil)
    }

    func testSkipOnlySettledVisibleActivationWithoutStaleHint() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let root = globalFocus.workspace.rootTilingContainer
        let a = day.open(in: root, app: TestApp(pid: 101))
        let b = day.open(in: root, app: TestApp(pid: 102))
        XCTAssertTrue(b.focusWindow())
        func skip(_ hint: TileActivation? = nil, pid: Int32 = 102, mouse: Bool = false) -> Bool {
            canSkipActivationLayout(pid: pid, observed: (b, true), handoff: hint, mouseDown: mouse)
        }
        XCTAssertFalse(skip())
        try await globalFocus.workspace.layoutWorkspace()
        XCTAssertTrue(skip())
        XCTAssertFalse(skip(pid: 101))
        XCTAssertFalse(skip(mouse: true))
        XCTAssertFalse(canSkipActivationLayout(pid: 102, observed: nil, handoff: nil, mouseDown: false))
        let hint = try XCTUnwrap(TileActivation(from: a, to: b, now: .now.advanced(by: .seconds(-1))))
        XCTAssertFalse(skip(hint))
        b.isFullscreen = true
        XCTAssertFalse(skip())
        b.isFullscreen = false
        XCTAssertTrue(a.focusWindow())
        XCTAssertFalse(skip())
    }

    func testActivationRestoresCoveringFullscreenSiblingBeforeEnumeration() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let workspace = globalFocus.workspace
        let cover = day.open(in: workspace.rootTilingContainer)
        let target = day.open(in: workspace.rootTilingContainer, app: TestApp(pid: 103))
        XCTAssertTrue(cover.focusWindow())
        cover.isFullscreen = true
        try await workspace.layoutWorkspace()
        XCTAssertTrue(cover.isFullscreen)
        XCTAssertTrue(target.focusWindow())
        func skip() -> Bool {
            canSkipActivationLayout(pid: 103, observed: (target, true), handoff: nil, mouseDown: false)
        }
        XCTAssertFalse(skip())
        try await workspace.layoutWorkspace()
        XCTAssertFalse(cover.isFullscreen)
        XCTAssertTrue(skip())
    }

    func testAdoptingHiddenWorkspaceStillNeedsEarlyLayout() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let other = Workspace.get(byName: "other")
        let app = TestApp(pid: 103)
        let target = day.open(in: other.rootTilingContainer, app: app)
        let previous = appForTests
        defer { appForTests = previous; updateFocusCache(nil) }
        target.nativeFocus()
        XCTAssertFalse(other.isVisible)
        let observed = try await syncFocusFromMacOs(.cancellable, forActivation: true)
        XCTAssertTrue(observed?.window === target)
        XCTAssertTrue(other.isVisible)
        try await other.layoutWorkspace()
        XCTAssertFalse(canSkipActivationLayout(pid: app.pid, observed: observed, handoff: nil, mouseDown: false))
    }

    func testParkingPreservesAppOrderAndIgnoresMovedWindows() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let hidden = Workspace.get(byName: "hidden")
        let first = day.open(in: hidden.rootTilingContainer)
        let other = day.open(in: hidden.rootTilingContainer, app: TestApp(pid: 101))
        let last = day.open(in: hidden.rootTilingContainer)
        let moved = day.open(in: globalFocus.workspace.rootTilingContainer)
        var parked: [Window] = []
        try await WorkspaceParking.park([first, moved, other, last], in: hidden, corner: .bottomLeftCorner) { window in
            if window === first { await Task.yield() }
            if window === last { XCTAssertTrue(parked.contains(first)) }
            parked.append(window)
        }
        XCTAssertEqual(parked.count, 3)
        XCTAssertEqual(Set(parked), [first, other, last])
    }

    func testCancelledReadCannotParkAWindow() async {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let hidden = Workspace.get(byName: "hidden")
        let window = day.open(in: hidden.floatingWindowsContainer)
        let parking = WindowCornerParking()
        let scheduler = DesktopSessionCoordinator()
        window.onGetAxRect = { scheduler.schedule(.event) {} }
        var cancelled = false
        scheduler.schedule(.event) {
            do {
                try await parking.hide(window, in: .bottomLeftCorner, on: nil, appId: nil)
            } catch is CancellationError {
                cancelled = true
            } catch {
                XCTFail("Unexpected error: \(error)")
            }
        }
        while let active = scheduler.active { await active.value }
        XCTAssertTrue(cancelled)
        XCTAssertFalse(parking.isHidden)
        XCTAssertTrue(window.frameReasons.isEmpty)
        XCTAssertNil(window.lastFloatingSize)
    }

    func testParkingStopsWhenRevealed() async throws {
        let day = LifecycleScenario(monitors: lifecycleMonitors(1))
        let hidden = Workspace.get(byName: "hidden")
        let a = day.open(in: hidden.rootTilingContainer, app: TestApp(pid: 101))
        let b = day.open(in: hidden.rootTilingContainer, app: TestApp(pid: 102))
        var parked: [Window] = []
        try await WorkspaceParking.park([a, b], in: hidden, corner: .bottomLeftCorner) { window in
            parked.append(window)
            XCTAssertTrue(hidden.focusWorkspace())
        }
        XCTAssertEqual(parked.count, 1)
    }
}
