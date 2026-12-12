import AppKit
import Common

/// First line of defence against lock screen
///
/// When you lock the screen, all accessibility API becomes unobservable (all attributes become empty, window id
/// becomes nil, etc.) which tricks AeroSpace into thinking that all windows were closed.
/// Keep a snapshot during that loss, but only let windows that disappeared in it trigger a restore.
/// macOS can reuse a closed window's native ID for an unrelated window in the same process.
@MainActor private var closedWindowsCache = FrozenWorld(monitors: [], windowIds: [])

@MainActor private var pendingReturns: Set<OpaqueWindowId> = []

@MainActor func isClosedWindowCached(_ windowId: OpaqueWindowId) -> Bool {
    pendingReturns.contains(windowId)
}

struct FrozenMonitor: Sendable {
    let visibleWorkspace: String?
    let topLeftCorner: Point
    let workspaces: [FrozenWorkspace]

    @MainActor init(_ monitor: Monitor) {
        self.topLeftCorner = monitor.info.rect.topLeftCorner
        let container = monitor.children.first as? WorkspacesContainer
        let workspaces = container?.children.filterIsInstance(of: Workspace.self) ?? []
        self.workspaces = workspaces.map(FrozenWorkspace.init)
        self.visibleWorkspace = workspaces.first(where: { $0.isVisible })?.name
    }
}

struct FrozenWorkspace: Sendable {
    let name: String
    let rootTilingNode: FrozenContainer?
    let floatingWindows: [FrozenWindow]
    let macosUnconventionalWindows: [FrozenWindow]
    let mostRecentWindowId: OpaqueWindowId?

    @MainActor init(_ workspace: Workspace) {
        name = workspace.name
        mostRecentWindowId = workspace.mostRecentWindowRecursive?.windowId
        // Workspace accessors lazily create containers, which changes the most recent child.
        let children = workspace.children
        rootTilingNode = children.filterIsInstance(of: TilingContainer.self).first.map(FrozenContainer.init)
        floatingWindows = children.filterIsInstance(of: FloatingWindowsContainer.self)
            .flatMap { $0.children }.filterIsInstance(of: Window.self).map(FrozenWindow.init)
        macosUnconventionalWindows = children.filter { $0 is MacosHiddenAppsWindowsContainer || $0 is MacosFullscreenWindowsContainer }
            .flatMap { $0.children }.filterIsInstance(of: Window.self).map(FrozenWindow.init)
    }
}

@MainActor func cacheClosedWindowIfNeeded(disappearing: [Window], screenLocked: Bool) {
    // A lock notification can race enumeration. Without a lock signal require simultaneous
    // loss of the entire desktop across processes, never a sequence of unrelated closes.
    let missing = disappearing.filter { $0.nodeWorkspace != nil }
    if !screenLocked && Set(missing.map { $0.app.pid }).count < 2 { return }
    let allWindowIds = Workspace.all.flatMap { collectAllWindowIdsRecursive($0) }.toSet()
    let lost = missing.map(\.windowId).toSet()
    guard !lost.isEmpty, screenLocked || lost == allWindowIds else { return }
    if !allWindowIds.isSubset(of: closedWindowsCache.windowIds) {
        closedWindowsCache = FrozenWorld(
            monitors: Monitor.all.map(FrozenMonitor.init),
            windowIds: allWindowIds,
        )
        pendingReturns = []
    }
    pendingReturns.formUnion(lost)
}

@MainActor func restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: Window) async throws -> Bool {
    guard pendingReturns.remove(newlyDetectedWindow.windowId) != nil else { return false }
    let snapshot = closedWindowsCache
    if pendingReturns.isEmpty { resetClosedWindowsCache() }
    let monitors = globalUnsortedMonitorInfos
    let topLeftCornerToMonitorInfo = monitors.grouped { $0.rect.topLeftCorner }

    for monitor in snapshot.monitors {
        for frozenWorkspace in monitor.workspaces {
            let workspace = Workspace.get(byName: frozenWorkspace.name)
            _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
                .singleOrNil()?
                .bindWorkspace(workspace)
            for frozenWindow in frozenWorkspace.floatingWindows {
                MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
            }
            for frozenWindow in frozenWorkspace.macosUnconventionalWindows { // Will get fixed by normalizations
                MacWindow.get(byId: frozenWindow.id)?.bindAsFloatingWindow(to: workspace)
            }
            if let root = frozenWorkspace.rootTilingNode {
                let prevRoot = workspace.rootTilingContainer // Save prevRoot into a variable to avoid it being garbage collected earlier than needed
                let potentialOrphans = prevRoot.allLeafWindowsRecursive
                prevRoot.unbindFromParent()
                restoreTreeRecursive(frozenContainer: root, parent: workspace, index: INDEX_BIND_LAST)
                for window in (potentialOrphans - workspace.rootTilingContainer.allLeafWindowsRecursive) {
                    _ = try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
                }
            }
            if let mostRecentWindow = frozenWorkspace.mostRecentWindowId.flatMap({ MacWindow.get(byId: $0) }),
               mostRecentWindow.nodeWorkspace == workspace
            {
                mostRecentWindow.markAsMostRecentChild()
            }
        }

        if let name = monitor.visibleWorkspace {
            _ = topLeftCornerToMonitorInfo[monitor.topLeftCorner]?
                .singleOrNil()?
                .setVisibleWorkspace(Workspace.get(byName: name))
        }
    }
    return true
}

@discardableResult
@MainActor
private func restoreTreeRecursive(frozenContainer: FrozenContainer, parent: NonLeafTreeNodeObject, index: Int) -> Bool {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: frozenContainer.weight,
        frozenContainer.orientation,
        frozenContainer.layout,
        index: index,
    )
    defer {
        for index in frozenContainer.childIndicesInMruOrder.reversed() {
            container.children.getOrNil(atIndex: index)?.markAsMostRecentChild()
        }
    }

    for (index, child) in frozenContainer.children.enumerated() {
        switch child {
            case .window(let w):
                // Stop the loop if can't find the window, because otherwise all the subsequent windows will have incorrect index
                guard let window = MacWindow.get(byId: w.id) else { return false }
                window.bind(to: container, adaptiveWeight: w.weight, index: index)
            case .container(let c):
                // There is no reason to continue
                if !restoreTreeRecursive(frozenContainer: c, parent: container, index: index) { return false }
        }
    }
    return true
}

/// An ordinary close during staged recovery invalidates the snapshot if it still references
/// that ID. Otherwise a late return can rebind the closed window's replacement too.
@MainActor func invalidateClosedWindowsCacheIfNeeded(removing id: OpaqueWindowId) {
    if closedWindowsCache.windowIds.contains(id) && !pendingReturns.contains(id) {
        resetClosedWindowsCache()
    }
}

/// Layout commands and mouse manipulations also supersede any unfinished recovery.
@MainActor func resetClosedWindowsCache() {
    pendingReturns = []
    closedWindowsCache = FrozenWorld(monitors: [], windowIds: [])
}
