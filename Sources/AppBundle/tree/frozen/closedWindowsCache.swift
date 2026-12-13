import AppKit
import Common

@MainActor private let closedWindowsCache = ScreenLockRecovery()

@MainActor func isClosedWindowCached(_ windowId: OpaqueWindowId) -> Bool {
    closedWindowsCache.isPending(windowId)
}

struct FrozenMonitor: Sendable {
    let visibleWorkspace: String?
    let topLeftCorner: Point
    let workspaces: [FrozenWorkspace]
}

struct FrozenWorkspace: Sendable {
    let name: String
    let rootTilingNode: FrozenContainer?
    let floatingWindows: [FrozenWindow]
    let macosUnconventionalWindows: [FrozenWindow]
    let mostRecentWindowId: OpaqueWindowId?
}

@MainActor func cacheClosedWindowIfNeeded(disappearing: [Window], screenLocked: Bool) {
    closedWindowsCache.capture(disappearing: disappearing, screenLocked: screenLocked)
}

@MainActor func restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: Window) async throws -> Bool {
    guard let snapshot = closedWindowsCache.takeSnapshot(for: newlyDetectedWindow.windowId) else { return false }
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

@MainActor func invalidateClosedWindowsCacheIfNeeded(removing id: OpaqueWindowId) {
    closedWindowsCache.invalidateIfRemoving(id)
}

/// Layout commands and mouse manipulations also supersede any unfinished recovery.
@MainActor func resetClosedWindowsCache() {
    closedWindowsCache.reset()
}
