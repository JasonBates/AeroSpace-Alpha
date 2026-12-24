import AppKit
import Common

@MainActor
private var moveWithMouseTask: Task<(), any Error>? = nil

func movedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let nativeWindowId = ax.containingNativeWindowId().valueOrNil()
    let notif = notif as String
    let pid = axTaskLocalAppThreadToken.orDie().pid
    Task.startUnstructured { @MainActor in
        let window = nativeWindowId.flatMap { nativeWindowId in Window.get(byNativeId: nativeWindowId, pid: pid) }
        try await onWindowMoved(window, notif)
    }
}

@MainActor
func onWindowMoved(_ window: Window?, _ notif: String) async throws {
    guard let token: RunSessionGuard = .isServerEnabled else { return }
    guard let window, let target = try await mouseDragTarget(window) else {
        // Windows hidden in the corner are moved only by AeroSpace itself. Some apps (e.g. wxWidgets-based ones) report
        // AXMoved on every position write, so refreshing here would make hideInCorner re-trigger itself forever
        if window?.isHiddenInCorner == true { return }
        scheduleCancellableCompleteRefreshSession(.ax(notif))
        return
    }
    moveWithMouseTask?.cancel()
    moveWithMouseTask = Task.startUnstructured {
        try checkCancellation(.cancellable)
        try await runLightSession(.ax(notif), token) {
            try await moveWithMouse(window, target: target)
        }
    }
}

@MainActor
private func moveWithMouse(_ window: Window, target: MouseDragTarget) async throws {
    guard target.canApply(window, buttonDown: isLeftMouseButtonDown) else { return }
    resetClosedWindowsCache()
    switch window.windowParentCases {
        case .floatingWindowsContainer:
            try await moveFloatingWindow(window)
        case .macosFullscreenWindowsContainer, .macosMinimizedWindowsContainer, .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return // Unconventional windows can't be moved with mouse
        case .tilingContainer:
            moveTilingWindow(window)
        case nil: return
    }
}

@MainActor
private func moveFloatingWindow(_ window: Window) async throws {
    // Mark the window as dragged until the button is released (resetManipulatedWithMouseIfPossible),
    // so that layoutFloatingWindow leaves it alone meanwhile. Otherwise a layout pass that runs after
    // the centre has crossed onto another monitor, but before the rebinding below, pulls the window
    // back onto its old workspace's monitor; macOS carries the drag on from there, one monitor
    // behind the pointer, and that is where the window is dropped (visible with three monitors).
    guard isLeftMouseButtonDown else { return }
    currentlyManipulatedWithMouseWindowId = window.windowId
    try await window.bindFloatingWindowToMonitorUnderCenter()
}

enum TabPlacement {
    case shown
    case dropped(Rect)

    @MainActor func target(at center: Point) -> Workspace? {
        guard let monitor = globalUnsortedMonitorInfos.first(where: { $0.rect.contains(center) }) else { return nil }
        if case .dropped(let expected) = self, expected != monitor.rect { return nil }
        return monitor.visibleWorkspace
    }
}

extension Window {
    /// Binds a floating window to the visible workspace of the monitor its centre is on
    @MainActor
    func bindFloatingWindowToMonitorUnderCenter() async throws {
        guard lifeStatus == .alive, isFloating, let workspace = nodeWorkspace else { return }
        let target = MouseDragTarget(self)
        guard let center = try await getCenter(.cancellable), target.isCurrent(self) else { return }
        let targetWorkspace = center.monitorApproximation.visibleWorkspace
        if targetWorkspace != workspace {
            FullscreenMovement.arrive(in: targetWorkspace) {
                bindAsFloatingWindow(to: targetWorkspace)
                return true
            }
        }
    }

    /// Binds the window to the visible workspace of the monitor macOS shows it on. For windows macOS moved by
    /// itself, e.g. a tab dragged out of its window or into another one (WindowsChangedByPress)
    @MainActor
    func bindToMonitorWhereShown(_ placement: TabPlacement = .shown) async throws {
        guard let parent, parent is TilingContainer || parent is FloatingWindowsContainer, let workspace = nodeWorkspace else { return }
        guard workspace.isVisible, !isHiddenInCorner, !isAwaitingOnWindowDetected, !isFullscreen else { return }
        let generation = nativeGeometryGeneration
        let revision = frameWriteRevision
        let gesture = tabPress?.id
        guard let center = try await getCenter(.cancellable) else { return }
        try checkCancellation(.cancellable)
        guard nativeGeometryGeneration == generation, revision == frameWriteRevision, self.parent === parent,
              nodeWorkspace === workspace, workspace.isVisible, !isHiddenInCorner,
              gesture == tabPress?.id else { return }
        // Windows of hidden workspaces are parked in a corner, with their centre off every screen
        guard let targetWorkspace = placement.target(at: center), targetWorkspace != workspace else { return }
        let wasFocused = globalFocus.windowOrNil === self
        FullscreenMovement.arrive(in: targetWorkspace) {
            if parent is FloatingWindowsContainer {
                bindAsFloatingWindow(to: targetWorkspace)
            } else {
                bind(to: targetWorkspace.rootTilingContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            }
            return true
        }
        if wasFocused { _ = focusWindow() }
    }
}

/// An app can still be animating a dropped tab when layout writes its tile. The animation ends elsewhere, and layout
/// then skips the tile because its target has not changed. Look again once the animation has had time to end.
@MainActor
func checkTileAfterTabDrop(_ windowId: OpaqueWindowId) {
    if isUnitTest { return }
    Task.startUnstructured { @MainActor in
        for delay in [Duration.milliseconds(600), .milliseconds(900)] {
            try await Task.sleep(for: delay)
            guard RunSessionGuard.isServerEnabled != nil, !isLeftMouseButtonDown, let window = Window.get(byId: windowId) else { return }
            if try await window.forgetTileIfMovedAway() {
                scheduleCancellableCompleteRefreshSession(.ax("tabDropSettled"))
            }
        }
    }
}

extension Window {
    /// Compares only the position: an app may refuse a tile's size.
    @MainActor
    func forgetTileIfMovedAway() async throws -> Bool {
        guard let applied = lastAppliedLayoutPhysicalRect, parent is TilingContainer, lifeStatus == .alive,
              !isHiddenInCorner, windowId != currentlyManipulatedWithMouseWindowId else { return false }
        let generation = nativeGeometryGeneration
        let revision = frameWriteRevision
        guard let shown = try await getAxRect(.cancellable) else { return false }
        guard nativeGeometryGeneration == generation, frameWriteRevision == revision, lastAppliedLayoutPhysicalRect == applied,
              abs(shown.topLeftX - applied.topLeftX) > 1 || abs(shown.topLeftY - applied.topLeftY) > 1 else { return false }
        lastAppliedLayoutPhysicalRect = nil
        return true
    }
}

@MainActor
private func moveTilingWindow(_ window: Window) {
    noAwait {
        currentlyManipulatedWithMouseWindowId = window.windowId
        window.lastAppliedLayoutPhysicalRect = nil
        let mouseLocation = mouseLocation
        let targetWorkspace = mouseLocation.monitorApproximation.visibleWorkspace
        let swapTarget = mouseLocation
            .findWindowRecursively(in: targetWorkspace.rootTilingContainer, virtual: false, fullscreenCoversAll: false)?
            .takeIf { $0 != window }
        if targetWorkspace != window.nodeWorkspace { // Move window to a different monitor
            let parent: TilingContainer
            let index: Int
            if let swapTarget,
               let (_parent, _index) = swapTarget.nearestAliveTilingParent(),
               let targetRect = swapTarget.lastAppliedLayoutPhysicalRect
            {
                parent = _parent
                index = mouseLocation.getProjection(_parent.orientation) >= targetRect.center.getProjection(_parent.orientation)
                    ? _index + 1
                    : _index
            } else {
                parent = targetWorkspace.rootTilingContainer
                index = 0
            }
            FullscreenMovement.arrive(in: targetWorkspace) {
                window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: index)
                return true
            }
        } else if let swapTarget {
            swapWindows(mruDominant: window, swapTarget)
        }
    }
}

@MainActor
func swapWindows(mruDominant window1: Window, _ window2: Window) {
    if window1 == window2 { return }

    let binding2 = window2.unbindFromParent()
    let binding1 = window1.unbindFromParent()

    window2.bind(to: binding1.parent, adaptiveWeight: binding1.adaptiveWeight, index: binding1.index)
    window1.bind(to: binding2.parent, adaptiveWeight: binding2.adaptiveWeight, index: binding2.index)
}

extension Point {
    @MainActor
    func findWindowRecursively(
        in tree: TilingContainer,
        virtual: Bool,
        fullscreenCoversAll: Bool,
    ) -> Window? {
        if fullscreenCoversAll {
            if let window = tree.mostRecentWindowRecursive, window.isFullscreen {
                return window
            }
        }
        return _findWindowRecursively(in: tree, virtual: virtual)
    }

    @MainActor
    private func _findWindowRecursively(in tree: TilingContainer, virtual: Bool) -> Window? {
        let point = self
        let target: TreeNode? = switch tree.layout {
            case .tiles:
                tree.inhabitedChildren.first(where: {
                    (virtual ? $0.lastAppliedLayoutVirtualRect : $0.lastAppliedLayoutPhysicalRect)?.contains(point) == true
                })
            case .accordion:
                tree.mostRecentInhabitedChild
        }
        guard let target else { return nil }
        return switch target.tilingTreeNodeCasesOrDie() {
            case .window(let window): window
            case .tilingContainer(let container): _findWindowRecursively(in: container, virtual: virtual)
        }
    }
}
