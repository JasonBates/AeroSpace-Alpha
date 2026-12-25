import Common

/// Remember the original screen even through another disconnect or an Alpha
/// restart. Older layouts and virtual displays can lack a hardware identity.
struct DisplacedHome: Codable, Equatable, Sendable {
    let displayUUID: String?
    let topLeftX: Double
    let topLeftY: Double
    let wasVisible: Bool

    var point: Point { Point(x: topLeftX, y: topLeftY) }
}

@MainActor private(set) var displacedHomes: [String: DisplacedHome] = [:]

@MainActor
enum DisplayRecovery {
    /// Keep the focused workspace visible during an automatic move without clearing its home.
    static func displace(_ source: WorkspacesContainer, from monitor: Monitor, to mainMonitor: Monitor) {
        let fallback = mainMonitor.getWorkspacesContainerOrCreate()
        let point = monitor.info.rect.topLeftCorner
        for workspace in source.children.filterIsInstance(of: Workspace.self) {
            if displacedHomes[workspace.name] == nil {
                displacedHomes[workspace.name] = DisplacedHome(
                    displayUUID: monitor.displayUUID, topLeftX: point.x, topLeftY: point.y,
                    wasVisible: workspace.name == source.visibleWorkspaceNameOrStale,
                )
            }
            workspace.bind(to: fallback, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            if workspace.name == focusedWorkspaceNameIfInitialized {
                fallback.showBoundWorkspace(workspace)
            }
        }
    }

    /// Fall back to the corner for old saves or unavailable identities, never
    /// when a known different display is using the old coordinates.
    static func matchingMonitor(uuid: String?, point: Point, among monitors: [Monitor]) -> Monitor? {
        if let uuid, let exact = monitors.singleOrNil(where: { $0.displayUUID == uuid }) { return exact }
        return monitors.singleOrNil { monitor in
            monitor.info.rect.topLeftCorner == point && (uuid == nil || monitor.displayUUID == nil || monitor.displayUUID == uuid)
        }
    }

    static func restore(on monitors: [Point: Monitor], newMonitors: [Monitor]) {
        if displacedHomes.isEmpty { return }
        let live = Array(monitors.values)
        for workspace in Workspace.all {
            guard let home = displacedHomes[workspace.name],
                  let monitor = matchingMonitor(uuid: home.displayUUID, point: home.point, among: live)
            else { continue }
            let container = monitor.getWorkspacesContainerOrCreate()
            forgetDisplacedWorkspace(named: workspace.name)
            if container.bindWorkspace(workspace), home.wasVisible, newMonitors.contains(where: { $0 === monitor }) {
                container.showBoundWorkspace(workspace)
            }
        }
    }

    /// Using a workspace on the only screen says nothing about where it belongs once there are more.
    static func recordChoice(of monitor: Monitor, for workspace: Workspace) {
        if Monitor.all.count > 1 {
            workspace.chosenMonitor = monitor
        } else if workspace.chosenMonitor !== monitor {
            workspace.chosenMonitor = nil
        }
    }

    /// Workspaces live on the main monitor by default. When a laptop docks and the external display becomes the main
    /// one, take along the workspaces that nobody pinned to the laptop or put there while it had company (Alpha #6).
    static func followMain(from oldMain: Monitor, to newMain: Monitor) {
        if oldMain === newMain { return }
        let source = oldMain.getWorkspacesContainerOrCreate()
        let target = newMain.getWorkspacesContainerOrCreate()
        let targetShowsWorkspace = target.children.contains { ($0 as? Workspace)?.isVisible == true }
        for workspace in source.children.filterIsInstance(of: Workspace.self)
            where workspace.chosenMonitor !== oldMain && workspace.forceAssignedMonitorInfo == nil
        {
            let wasVisible = workspace.isVisible
            // Keep a saved home: its own display can still come back
            workspace.bind(to: target, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            if wasVisible && (!targetShowsWorkspace || workspace.name == focusedWorkspaceNameIfInitialized) {
                target.showBoundWorkspace(workspace)
            }
        }
    }

    static func resume(_ homes: [String: DisplacedHome]) {
        displacedHomes.merge(homes) { current, _ in current }
    }

    // The requested display is a stale snapshot of a monitor that `NSScreen.screens` no longer reports (the lid opening with
    // external monitors attached, or every display momentarily off). Retrying can never succeed: the old
    // recursive call ran until the stack guard was hit (EXC_BAD_ACCESS, issue #506). Fall back to the closest
    // live monitor instead; the next refresh, with a settled screen list, sorts it out.
    // Ported from AeroSpace-edge: https://github.com/vitorebatista/AeroSpace-edge/pull/64
    static func resolve(_ requested: MonitorInfo, in monitors: [Point: Monitor]) -> Monitor? {
        let point = requested.rect.topLeftCorner
        return monitors[point] ?? monitors.values.minBy { ($0.info.rect.topLeftCorner - point).vectorLength }
    }

    static func needsRearrangement(_ pointToMonitor: [Point: Monitor], current infos: [MonitorInfo]) -> Bool {
        // A monitor can keep its top-left corner and still change: resolution, Dock or menu bar size. Monitor caches its
        // MonitorInfo, and layout reads visibleRect from that cache, so refresh it whenever anything differs
        return pointToMonitor.count != infos.count || infos.contains { info in
            guard let cached = pointToMonitor[info.rect.topLeftCorner]?.info else { return true }
            return cached.displayID != info.displayID || cached.rect != info.rect || cached.visibleRect != info.visibleRect || cached.name != info.name ||
                cached.isMain != info.isMain || cached.monitorAppKitNsScreenScreensId != info.monitorAppKitNsScreenScreensId
        }
    }
}

/// macOS moves and resizes windows itself while the screens change (a display added, removed, or off and on again).
/// Forget what layout last applied, so that the next layout writes every tiled frame again: its redundant-write skip
/// would otherwise leave a window wherever macOS put it whenever its tile comes out the same as before
@MainActor func forgetAppliedWindowFrames() {
    for workspace in Workspace.all {
        for window in workspace.allLeafWindowsRecursive {
            window.lastAppliedLayoutPhysicalRect = nil
        }
    }
}

/// A garbage-collected workspace is gone: a new one under the same name must not follow the old one's monitor
@MainActor func forgetDisplacedWorkspace(named name: String) {
    displacedHomes[name] = nil
}

@MainActor func forgetDisplacedWorkspacesForTests() {
    check(isUnitTest)
    displacedHomes = [:]
}
