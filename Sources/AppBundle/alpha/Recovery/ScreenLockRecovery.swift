import Common

/// macOS can hide windows from Accessibility during lock, then return them in batches.
/// Only IDs lost during that interval may trigger a restore. An ordinary close can
/// release a native ID for an unrelated window in the same process.
@MainActor
final class ScreenLockRecovery {
    private var snapshot = FrozenWorld(monitors: [], windowIds: [])
    private var pendingReturns: Set<OpaqueWindowId> = []

    func isPending(_ id: OpaqueWindowId) -> Bool {
        pendingReturns.contains(id)
    }

    func capture(disappearing: [Window], screenLocked: Bool) {
        // A lock notification can race enumeration. Without a lock signal require simultaneous
        // loss of the entire desktop across processes, never a sequence of unrelated closes.
        let missing = disappearing.filter { $0.nodeWorkspace != nil }
        if !screenLocked && Set(missing.map { $0.app.pid }).count < 2 { return }
        let allWindowIds = Workspace.all.flatMap { collectAllWindowIdsRecursive($0) }.toSet()
        let lost = missing.map(\.windowId).toSet()
        guard !lost.isEmpty, screenLocked || lost == allWindowIds else { return }
        if !allWindowIds.isSubset(of: snapshot.windowIds) {
            snapshot = FrozenWorld(
                monitors: Monitor.all.map(FrozenMonitor.init),
                windowIds: allWindowIds,
            )
            pendingReturns = []
        }
        pendingReturns.formUnion(lost)
    }

    /// Consume the return before any asynchronous relayout can observe it a second time.
    func takeSnapshot(for id: OpaqueWindowId) -> FrozenWorld? {
        guard pendingReturns.remove(id) != nil else { return nil }
        let captured = snapshot
        if pendingReturns.isEmpty { reset() }
        return captured
    }

    /// An ordinary close invalidates a snapshot still referring to the ID. Otherwise
    /// a late return could rebind the closed window's replacement too.
    func invalidateIfRemoving(_ id: OpaqueWindowId) {
        if snapshot.windowIds.contains(id) && !pendingReturns.contains(id) {
            reset()
        }
    }

    func reset() {
        pendingReturns = []
        snapshot = FrozenWorld(monitors: [], windowIds: [])
    }
}

/// Capture only existing containers. Lazy accessors could create new ones and change focus.
extension FrozenMonitor {
    @MainActor fileprivate init(_ monitor: Monitor) {
        self.topLeftCorner = monitor.info.rect.topLeftCorner
        let container = monitor.children.first as? WorkspacesContainer
        let workspaces = container?.children.filterIsInstance(of: Workspace.self) ?? []
        self.workspaces = workspaces.map(FrozenWorkspace.init)
        self.visibleWorkspace = workspaces.first(where: { $0.isVisible })?.name
    }
}

extension FrozenWorkspace {
    @MainActor fileprivate init(_ workspace: Workspace) {
        name = workspace.name
        mostRecentWindowId = workspace.mostRecentWindowRecursive?.windowId
        let children = workspace.children
        rootTilingNode = children.filterIsInstance(of: TilingContainer.self).first.map(FrozenContainer.init)
        floatingWindows = children.filterIsInstance(of: FloatingWindowsContainer.self)
            .flatMap { $0.children }.filterIsInstance(of: Window.self).map(FrozenWindow.init)
        macosUnconventionalWindows = children.filter { $0 is MacosHiddenAppsWindowsContainer || $0 is MacosFullscreenWindowsContainer }
            .flatMap { $0.children }.filterIsInstance(of: Window.self).map(FrozenWindow.init)
    }
}
