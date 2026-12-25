import Common
import Foundation

extension WorkspacesContainer {
    @MainActor func setVisibleWorkspace(_ workspace: Workspace) -> Bool {
        if !bindWorkspace(workspace) { return false }
        showBoundWorkspace(workspace)
        return true
    }

    // Automatic fallback after unplugging a screen changes visibility without replacing the saved home.
    @MainActor func showBoundWorkspace(_ workspace: Workspace) {
        check(workspace.parent === self)
        if visibleWorkspaceNameOrStale == workspace.name { return }
        prevVisibleWorkspaceName = visibleWorkspaceNameOrStale
        visibleWorkspaceNameOrStale = workspace.name
    }

    @MainActor func getVisibleWorkspaceOrCreate(parent: Monitor) -> Workspace {
        let workspace = children.filterIsInstance(of: Workspace.self).first { $0.name == visibleWorkspaceNameOrStale }?
            .takeIf { $0.parent === self }
        if let workspace { return workspace }

        let stub = getStubWorkspace(forPoint: parent.info.rect.topLeftCorner)
        if setVisibleWorkspace(stub) { return stub }
        // The screens changed after this monitor was last updated, so the stub is pinned to a corner the monitor
        // doesn't have (upstream discussion 2460). Show what is already here. The next refresh returns pinned
        // workspaces to their monitors.
        let fallback = mostRecentChild as? Workspace ?? getEmptyUnpinnedWorkspace()
        if fallback.parent !== self { check(bindWorkspace(fallback)) }
        showBoundWorkspace(fallback)
        return fallback
    }

    @MainActor func bindWorkspace(_ workspace: Workspace) -> Bool {
        guard let parent = parent as? Monitor else { return false }
        if !isValidAssignment(workspace: workspace, point: parent.info.rect.topLeftCorner) { return false }
        workspace.bind(to: self, adaptiveWeight: 1, index: INDEX_BIND_LAST)
        forgetDisplacedWorkspace(named: workspace.name) // Placed explicitly: don't return it to an old monitor
        DisplayRecovery.recordChoice(of: parent, for: workspace)
        return true
    }
}

// The returned workspace must be invisible and it must belong to the requested monitor
@MainActor func getStubWorkspace(for monitor: MonitorInfo) -> Workspace { // todo revisit this API
    getStubWorkspace(forPoint: monitor.rect.topLeftCorner)
}

// todo accepting point parameter looks suboptimal
@MainActor private func getStubWorkspace(forPoint point: Point) -> Workspace {
    let container = point.monitorApproximation.toMonitorOrRearrangeMonitors().getWorkspacesContainerOrCreate()
    // When a displaced workspace goes home, the workspace it covered may be
    // pinned to this very monitor. Prefer it over the last workspace rebound by a refresh.
    if let prev = container.prevVisibleWorkspaceName.map({ Workspace.get(byName: $0) }),
       !prev.isVisible && prev.workspaceMonitorInfo.rect.topLeftCorner == point && isValidAssignment(workspace: prev, point: point)
    {
        return prev
    }
    if let candidate = container.mostRecentChild as? Workspace {
        return candidate
    }
    return getEmptyUnpinnedWorkspace()
}

@MainActor private func getEmptyUnpinnedWorkspace() -> Workspace {
    (1 ... Int.max).lazy
        .map { Workspace.get(byName: String($0)) }
        .first { $0.isEffectivelyEmpty && !$0.isVisible && !config.persistentWorkspaces.contains($0.name) && $0.forceAssignedMonitorInfo == nil }
        .orDie("Can't create empty workspace")
}

@MainActor func isValidAssignment(workspace: Workspace, point: Point) -> Bool {
    switch workspace.forceAssignedMonitorInfo {
        case let forceAssigned? where forceAssigned.rect.topLeftCorner != point: false
        default: true
    }
}
