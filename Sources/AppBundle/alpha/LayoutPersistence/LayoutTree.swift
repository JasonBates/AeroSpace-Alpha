import AppKit
import Common

@MainActor func persistedIdentity(of window: Window) -> PersistedWindowIdentity? {
    guard let nativeWindowId = window.nativeWindowId else { return nil }
    let launchDate = (window.app as? MacApp)?.nsApp.launchDate
    return PersistedWindowIdentity(
        nativeWindowId: nativeWindowId,
        pid: window.app.pid,
        bundleId: window.app.rawAppBundleId,
        launchedAtMillis: launchDate.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) },
    )
}

// MARK: - Capture

@MainActor func capturePersistedLayout() -> PersistedLayout {
    PersistedLayout(monitors: Monitor.all.compactMap { monitor in
        let container = monitor.getWorkspacesContainerOrCreate()
        let workspaces = container.children.filterIsInstance(of: Workspace.self)
            .map(PersistedWorkspace.init)
            .filter { !$0.allWindowIds.isEmpty }
        if workspaces.isEmpty { return nil }
        let corner = monitor.info.rect.topLeftCorner
        return PersistedMonitor(
            topLeftX: corner.x,
            topLeftY: corner.y,
            visibleWorkspace: container.getVisibleWorkspaceOrCreate(parent: monitor).name,
            workspaces: workspaces,
            displayUUID: monitor.displayUUID,
        )
    })
}

extension PersistedWorkspace {
    @MainActor fileprivate init(_ workspace: Workspace) {
        name = workspace.name
        displacedHome = displacedHomes[workspace.name]
        root = PersistedContainer(workspace.rootTilingContainer)
        floating = workspace.floatingWindows.compactMap(PersistedWindow.init)
        let parkedWindows = workspace.macOsNativeHiddenAppsWindowsContainer.children +
            workspace.macOsNativeFullscreenWindowsContainer.children
        parked = parkedWindows.filterIsInstance(of: Window.self).compactMap { window in
            persistedIdentity(of: window).map {
                PersistedParkedWindow(
                    id: $0,
                    wasFloating: window.layoutReason == .macos(prevParentKind: .floatingWindowsContainer),
                    floatingFrame: window.savedFloatingFrame,
                    singleWindowWidthAdjustment: window.persistedWidthAdjustment,
                )
            }
        }
    }
}

extension PersistedContainer {
    @MainActor fileprivate init(_ container: TilingContainer) {
        children = container.children.compactMap {
            switch $0.nodeCases {
                case .window(let window): PersistedWindow(window).map(PersistedNode.window)
                case .tilingContainer(let child): .container(PersistedContainer(child))
                default: nil
            }
        }
        layout = container.layout.rawValue
        orientation = container.orientation == .h ? "h" : "v"
        weight = frozenWeightOrNil(container) ?? 1
    }

    fileprivate var parsedLayout: Layout { Layout(rawValue: layout) ?? .tiles }
    fileprivate var parsedOrientation: Orientation { orientation == "v" ? .v : .h }
}

extension Window {
    @MainActor fileprivate var persistedWidthAdjustment: Double? {
        singleWindowWidthAdjustment == 0 ? nil : singleWindowWidthAdjustment
    }
}

extension PersistedWindow {
    @MainActor fileprivate init?(_ window: Window) {
        guard let id = persistedIdentity(of: window) else { return nil }
        self.id = id
        weight = frozenWeightOrNil(window) ?? 1
        singleWindowWidthAdjustment = window.persistedWidthAdjustment
        floatingFrame = window.isFloating ? window.savedFloatingFrame : nil
    }
}

// MARK: - Restore

/// Puts the windows that are still around back where the saved layout has them. Returns the windows it placed.
///
/// Windows the saved layout doesn't know stay on the workspace they were detected on, tiled after the restored
/// ones. A window that is currently minimized or taken for a popup is left alone: it isn't part of any workspace.
@MainActor
@discardableResult
func applyPersistedLayout(_ layout: PersistedLayout, to windows: [Window]) async throws -> Set<PersistedWindowIdentity> {
    var present: [PersistedWindowIdentity: Window] = [:]
    let placements = pendingPlacements(of: layout)
    for window in windows {
        guard let id = persistedIdentity(of: window), let placement = placements[id] ?? layout.deferred?[id], window.isRestorableNow else { continue }
        window.restoreWindowState(placement)
        present[id] = window
    }
    if present.isEmpty { return [] }
    // The focus is a window and the workspace it was on. Moving the window to another workspace separates the
    // two, and the focus then falls back to the workspace alone. Focus the window again once it is in place
    let focusedWindow = globalFocus.windowOrNil
    let restoredWindows = present.values.map(ObjectIdentifier.init).toSet()
    let monitors = Monitor.all
    var pendingHomes: [String: DisplacedHome] = [:]
    var returning: [(WorkspacesContainer, Workspace)] = []
    // A window's parent is a weak reference. The replaced roots must outlive the loop: windows still bound to
    // them belong to workspaces restored later, or are tiled again below
    var replacedRoots: [TilingContainer] = []
    defer { withExtendedLifetime(replacedRoots) {} }

    for monitor in layout.monitors {
        let point = Point(x: monitor.topLeftX, y: monitor.topLeftY)
        let monitorInfo = DisplayRecovery.matchingMonitor(uuid: monitor.displayUUID, point: point, among: monitors)?.info
        var restoredOnMonitor = false
        var visibleReturned = false
        for saved in monitor.workspaces where saved.allWindowIds.contains(where: { present[$0] != nil }) {
            let workspace = Workspace.get(byName: saved.name)
            if let home = saved.displacedHome,
               let original = DisplayRecovery.matchingMonitor(uuid: home.displayUUID, point: home.point, among: monitors)
            {
                if saved.name == monitor.visibleWorkspace { visibleReturned = true }
                let container = original.getWorkspacesContainerOrCreate()
                if container.bindWorkspace(workspace), home.wasVisible { returning.append((container, workspace)) }
            } else {
                restoredOnMonitor = true
                _ = monitorInfo?.bindWorkspace(workspace)
                if let home = saved.displacedHome {
                    pendingHomes[saved.name] = home
                } else if monitorInfo == nil, let uuid = monitor.displayUUID {
                    pendingHomes[saved.name] = DisplacedHome(
                        displayUUID: uuid, topLeftX: point.x, topLeftY: point.y, wasVisible: saved.name == monitor.visibleWorkspace,
                    )
                }
            }

            // Tiled windows that were not in the tree when it was saved: parked ones, and ones parked now
            var tileLast: [Window] = []
            let isInTree: (PersistedWindowIdentity) -> Bool = { present[$0]?.isParkedNow == false }
            for tiled in saved.root.allWindows {
                guard let window = present[tiled.id], window.isParkedNow else { continue }
                window.repark(on: workspace, wasFloating: false)
            }
            for window in saved.floating {
                guard let present = present[window.id] else { continue }
                if present.isParkedNow {
                    present.repark(on: workspace, wasFloating: true)
                } else {
                    present.bindAsFloatingWindow(to: workspace)
                }
            }
            for parked in saved.parked {
                guard let window = present[parked.id] else { continue }
                if window.isParkedNow {
                    window.repark(on: workspace, wasFloating: parked.wasFloating)
                } else if parked.wasFloating {
                    window.bindAsFloatingWindow(to: workspace)
                } else {
                    tileLast.append(window)
                }
            }

            if let root = saved.root.pruned(keeping: isInTree) {
                let prevRoot = workspace.rootTilingContainer
                replacedRoots.append(prevRoot)
                let unknown = prevRoot.allLeafWindowsRecursive.filter { !restoredWindows.contains(ObjectIdentifier($0)) }
                prevRoot.unbindFromParent()
                restoreTreeRecursive(root, parent: workspace, index: INDEX_BIND_LAST, present)
                tileLast = unknown + tileLast
            }
            for window in tileLast {
                _ = try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
            }
        }
        if restoredOnMonitor, !visibleReturned {
            _ = monitorInfo?.setVisibleWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
        }
    }
    for (container, workspace) in returning where workspace.parent === container {
        container.showBoundWorkspace(workspace)
    }
    // A deferred window may already have arrived in the startup enumeration.
    for (id, placement) in layout.deferred ?? [:] where placements[id] == nil {
        try await present[id]?.restorePlacement(placement)
    }
    if let focusedWindow, restoredWindows.contains(ObjectIdentifier(focusedWindow)) {
        _ = focusedWindow.focusWindow()
    }
    DisplayRecovery.resume(pendingHomes)
    return present.keys.toSet()
}

@MainActor
private func restoreTreeRecursive(
    _ saved: PersistedContainer,
    parent: NonLeafTreeNodeObject,
    index: Int,
    _ present: [PersistedWindowIdentity: Window],
) {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: saved.weight,
        saved.parsedOrientation,
        saved.parsedLayout,
        index: index,
    )
    for child in saved.children { // Already pruned: every window is present
        switch child {
            case .window(let window):
                present[window.id]?.bind(to: container, adaptiveWeight: window.weight, index: INDEX_BIND_LAST)
            case .container(let child):
                restoreTreeRecursive(child, parent: container, index: INDEX_BIND_LAST, present)
        }
    }
}

extension Window {
    /// In the hidden apps or the native fullscreen container of a workspace
    @MainActor fileprivate var isParkedNow: Bool {
        parent is MacosHiddenAppsWindowsContainer || parent is MacosFullscreenWindowsContainer
    }

    /// Minimized windows and popups belong to no workspace, so there is nowhere to put them back to
    @MainActor var isRestorableNow: Bool {
        switch parent {
            case is TilingContainer, is FloatingWindowsContainer: true
            default: isParkedNow
        }
    }

    /// Moves a parked window to the same kind of container on another workspace. normalizeLayoutReason gives it
    /// a tile or floats it, per wasFloating, once the app is shown again or the window leaves fullscreen
    @MainActor fileprivate func repark(on workspace: Workspace, wasFloating: Bool) {
        let target: NonLeafTreeNodeObject = parent is MacosFullscreenWindowsContainer
            ? workspace.macOsNativeFullscreenWindowsContainer
            : workspace.macOsNativeHiddenAppsWindowsContainer
        layoutReason = .macos(prevParentKind: wasFloating ? .floatingWindowsContainer : .tilingContainer)
        bind(to: target, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
    }
}

extension Window {
    @MainActor func restoreWindowState(_ placement: PendingPlacement) {
        singleWindowWidthAdjustment = placement.singleWindowWidthAdjustment
        savedFloatingFrame = placement.isFloating ? placement.floatingFrame : nil
        needsFloatingFrameRestore = savedFloatingFrame != nil
    }

    @MainActor func restorePlacement(_ placement: PendingPlacement) async throws {
        let workspace = Workspace.get(byName: placement.workspace)
        if isParkedNow {
            repark(on: workspace, wasFloating: placement.isFloating)
        } else if placement.isFloating {
            bindAsFloatingWindow(to: workspace)
        } else {
            _ = try await relayoutWindow(on: workspace, .cancellable, forceTile: true)
        }
    }
}
