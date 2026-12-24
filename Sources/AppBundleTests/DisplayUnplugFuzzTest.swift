@testable import AppBundle
import Common
import Foundation
import OrderedCollections
import XCTest

/// Upstream discussion 2460: unplugging a display with pinned workspaces tripped the check in getVisibleWorkspaceOrCreate.
/// macOS can report new screens at any point, so nothing here tells Alpha about a change before it reads or acts.
@MainActor
final class DisplayUnplugFuzzTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    /// The displays left connected keep their order. The main one is always at the origin, so unplugging it moves the others.
    private func screens(_ connected: [Int], main: Int) -> [MonitorInfo] {
        connected.map { index in
            LifecycleMonitor(
                monitorAppKitNsScreenScreensId: index + 1, name: "Display \(index)",
                rect: Rect(topLeftX: CGFloat(index - main) * 2560, topLeftY: index == main ? 0 : CGFloat(index) * 40, width: 2560, height: 1440),
                isMain: index == main,
            )
        }
    }

    func testPinnedWorkspacesSurviveUnnoticedDisplayChanges() async throws {
        let names = (1 ... 9).map(String.init)
        for seed in UInt64(1) ... 12 {
            setUpWorkspacesForTests()
            var random = LifecycleRandom(seed: seed &* 7919)
            let style = Int(seed % 3)
            var trace = ["seed \(seed) style \(style)"]
            func log(_ step: String) { trace.append(step) }
            for (i, name) in names.enumerated() {
                switch style {
                    case 0: config.workspaceToMonitorForceAssignment[name] = [.sequenceNumber(i / 3 + 1)]
                    case 1: config.workspaceToMonitorForceAssignment[name] = [.sequenceNumber(3 - i / 3), .sequenceNumber(2), .main]
                    default: break
                }
            }
            if random.next(2) == 0 { config.persistentWorkspaces = OrderedSet(names) }
            setMonitorInfosForTests(screens([0, 1, 2], main: 1))
            var windows: [TestWindow] = []
            for step in 0 ..< 60 {
                let name = names[random.next(names.count)]
                switch random.next(12) {
                    case 0, 1, 2:
                        var connected = [0, 1, 2].filter { _ in random.next(2) == 0 }
                        if connected.isEmpty && random.next(3) != 0 { connected = [random.next(3)] }
                        let main = connected.isEmpty ? 0 : connected[random.next(connected.count)]
                        log("screens \(connected) main \(main)")
                        monitorInfosForTests = screens(connected, main: main)
                    case 3:
                        log("open on \(name)")
                        windows.append(TestWindow.new(id: OpaqueWindowId(UInt64(seed * 1000) + UInt64(step)), parent: Workspace.get(byName: name).rootTilingContainer))
                    case 4:
                        guard !windows.isEmpty else { continue }
                        let window = windows.remove(at: random.next(windows.count))
                        log("close \(window.windowId)")
                        cacheClosedWindowIfNeeded(disappearing: [window], screenLocked: random.next(2) == 0)
                        if window.isBound { window.unbindFromParent() }
                    case 5:
                        log("workspace \(name)")
                        _ = Workspace.get(byName: name).focusWorkspace()
                    case 6:
                        log("focus a window")
                        if let window = windows.randomElementForTest(&random), window.isBound { _ = window.focusWindow() }
                    case 7:
                        log("read visible workspaces")
                        for info in globalUnsortedMonitorInfos { _ = info.visibleWorkspace }
                    case 8:
                        log("read stale visible workspaces")
                        for monitor in Monitor.all { _ = monitor.info.visibleWorkspace }
                    case 9:
                        log("refresh model")
                        await refreshModel_nonCancellable()
                    case 10:
                        log("gcMonitors")
                        gcMonitors()
                    default:
                        log("move to monitor")
                        if let info = globalUnsortedMonitorInfos.first { _ = info.setVisibleWorkspace(Workspace.get(byName: name)) }
                }
            }
            // Once macOS settles, a full refresh must leave every window on a visible or known workspace
            log("settle")
            monitorInfosForTests = screens([0, 1, 2], main: 1)
            await refreshModel_nonCancellable()
            gcMonitors()
            await refreshModel_nonCancellable()
            for workspace in Workspace.all { try await workspace.layoutWorkspace() }
            XCTAssertEqual(Set(Monitor.all.map(\.info.rect.topLeftCorner)), Set(globalUnsortedMonitorInfos.map(\.rect.topLeftCorner)), trace.joined(separator: " > "))
            for window in windows { XCTAssertNotNil(window.nodeWorkspace, trace.joined(separator: " > ")) }
            if style == 0 {
                for (i, name) in names.enumerated() where Workspace.all.contains(where: { $0.name == name }) {
                    XCTAssertEqual(Workspace.get(byName: name).workspaceMonitorInfo.rect.topLeftX, CGFloat(i / 3 - 1) * 2560, trace.joined(separator: " > "))
                }
            }
        }
    }

    /// Only what Alpha does itself, in its order: a full refresh, or a shortcut's lighter one
    func testRefreshOrderSurvivesDisplayChanges() async {
        for seed in UInt64(1) ... 22 {
            setUpWorkspacesForTests()
            var random = LifecycleRandom(seed: seed &* 104_729)
            for i in 0 ..< 9 { config.workspaceToMonitorForceAssignment["\(i + 1)"] = [.sequenceNumber(i / 3 + 1)] }
            if seed % 2 == 0 { config.persistentWorkspaces = OrderedSet((1 ... 9).map(String.init)) }
            func changeScreens(oneIn odds: Int) {
                if random.next(odds) != 0 { return }
                let connected = [[0, 1, 2], [1, 2], [0, 1], [1], [0], [2], [0, 2]][random.next(7)]
                let main = connected.contains(1) ? 1 : connected[0]
                monitorInfosForTests = screens(connected, main: main)
            }
            // layoutWorkspaces takes the list once, then waits for apps after each monitor
            func layOut() { for info in globalUnsortedMonitorInfos { _ = info.visibleWorkspace; changeScreens(oneIn: 5) } }
            setMonitorInfosForTests(screens([0, 1, 2], main: 1))
            for i in 1 ... 9 where random.next(2) == 0 { TestWindow.new(id: OpaqueWindowId(UInt64(seed) * 100 + UInt64(i)), parent: Workspace.get(byName: "\(i)").rootTilingContainer) }
            for name in ["2", "8", "5"] { _ = Workspace.get(byName: name).focusWorkspace() }
            await refreshModel_nonCancellable()
            for _ in 0 ..< 12 {
                changeScreens(oneIn: 2)
                switch random.next(3) {
                    case 0:
                        await refreshModel_nonCancellable(); changeScreens(oneIn: 5); gcMonitors(); changeScreens(oneIn: 5); layOut()
                    case 1:
                        layOut(); await refreshModel_nonCancellable(); changeScreens(oneIn: 5); gcMonitors(); changeScreens(oneIn: 5); layOut()
                    default:
                        let name = "\(random.next(9) + 1)"
                        await refreshModel_nonCancellable(); _ = Workspace.get(byName: name).focusWorkspace()
                        await refreshModel_nonCancellable(); layOut()
                }
            }
        }
    }
}

extension [TestWindow] {
    fileprivate func randomElementForTest(_ random: inout LifecycleRandom) -> TestWindow? { isEmpty ? nil : self[random.next(count)] }
}
