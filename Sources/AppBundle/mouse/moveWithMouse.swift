import AppKit
import Common

@MainActor
private var moveWithMouseTask: Task<(), any Error>? = nil

func movedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let nativeWindowId = ax.containingNativeWindowId().valueOrNil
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
    guard let window, try await isManipulatedWithMouse(window) else {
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
            try await moveWithMouse(window)
        }
    }
}

@MainActor
private func moveWithMouse(_ window: Window) async throws { // todo cover with tests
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

extension Window {
    /// Binds a floating window to the visible workspace of the monitor its centre is on
    @MainActor
    func bindFloatingWindowToMonitorUnderCenter() async throws {
        guard lifeStatus == .alive, isFloating, let parent, let workspace = nodeWorkspace else { return }
        let generation = nativeGeometryGeneration
        guard let center = try await getCenter(.cancellable) else { return }
        // A delayed native reply must not move a replacement tab or undo a concurrent lifecycle change.
        guard nativeGeometryGeneration == generation, lifeStatus == .alive, isFloating,
              self.parent === parent, nodeWorkspace === workspace else { return }
        let targetWorkspace = center.monitorApproximation.visibleWorkspace
        if targetWorkspace != workspace {
            bindAsFloatingWindow(to: targetWorkspace)
        }
    }
}

@MainActor
private func moveTilingWindow(_ window: Window) {
    noAwait {
        guard isLeftMouseButtonDown else { return } // The mouse was released while runLightSession was awaiting. The drag is already finished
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
            window.bind(to: parent, adaptiveWeight: WEIGHT_AUTO, index: index)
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
