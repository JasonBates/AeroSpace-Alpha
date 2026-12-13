import Common

/// Where each workspace lived before its monitor disappeared, so that it goes back when a monitor appears at that
/// point again (wake from sleep, a cable glitch, the lid reopening). Cleared when the workspace is placed explicitly
@MainActor var workspaceNameToHomeMonitorPoint: [String: Point] = [:]
@MainActor private var homeMonitorPointToVisibleWorkspaceName: [Point: String] = [:]

@MainActor
enum DisplayRecovery {
    /// Keep the focused workspace visible during an automatic move without clearing its home.
    static func displace(_ source: WorkspacesContainer, from homePoint: Point, to mainMonitor: Monitor) {
        homeMonitorPointToVisibleWorkspaceName[homePoint] = source.visibleWorkspaceNameOrStale
        let fallback = mainMonitor.getWorkspacesContainerOrCreate()
        for workspace in source.children.filterIsInstance(of: Workspace.self) {
            workspaceNameToHomeMonitorPoint[workspace.name] = homePoint
            workspace.bind(to: fallback, adaptiveWeight: 1, index: INDEX_BIND_LAST)
            if workspace.name == focusedWorkspaceNameIfInitialized {
                fallback.showBoundWorkspace(workspace)
            }
        }
    }

    /// Upstream moves the workspaces of a vanished monitor to the main monitor for good, and a monitor that comes back
    /// shows an empty stub. Move them back instead, and show the workspace that was visible there
    static func restore(on monitors: [Point: Monitor], newMonitors: [Monitor]) {
        if workspaceNameToHomeMonitorPoint.isEmpty { return }
        for (point, monitor) in monitors {
            let container = monitor.getWorkspacesContainerOrCreate()
            for workspace in Workspace.all where workspaceNameToHomeMonitorPoint[workspace.name] == point {
                workspaceNameToHomeMonitorPoint[workspace.name] = nil
                // An explicit placement already cleared the saved home. A workspace still visible
                // here was shown automatically on disconnect and should follow its monitor back.
                _ = container.bindWorkspace(workspace)
            }
            // Only a monitor that has just appeared: one that was already there keeps showing what it showed
            if newMonitors.contains(where: { $0 === monitor }),
               let name = homeMonitorPointToVisibleWorkspaceName.removeValue(forKey: point),
               let workspace = Workspace.all.first(where: { $0.name == name }),
               workspace.parent === container
            {
                _ = container.setVisibleWorkspace(workspace)
            }
        }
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
            return cached.rect != info.rect || cached.visibleRect != info.visibleRect || cached.name != info.name ||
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
    workspaceNameToHomeMonitorPoint[name] = nil
    homeMonitorPointToVisibleWorkspaceName = homeMonitorPointToVisibleWorkspaceName.filter { $0.value != name }
}

@MainActor func forgetDisplacedWorkspacesForTests() {
    check(isUnitTest)
    workspaceNameToHomeMonitorPoint = [:]
    homeMonitorPointToVisibleWorkspaceName = [:]
}
