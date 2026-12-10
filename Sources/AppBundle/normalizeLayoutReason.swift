import AppKit
import Common

private let macosNativeFullscreenRestorePointKey = TreeNodeUserDataKey<MacosNativeFullscreenRestorePoint>(
    key: "macosNativeFullscreenRestorePoint",
)

private struct FlattenedParentRestorePoint {
    let outerBinding: BindingData
    let outerChildren: [TreeNode]
    let layout: Layout?
    let orientation: Orientation?
    let outerChildWeights: [CGFloat]?
    let outerChildWeightEdits: [Int]
    let proportionCache: AdaptiveLayoutProportionCache?

    @MainActor
    init?(parent: NonLeafTreeNodeObject) {
        guard let parent = parent as? TilingContainer,
              let outerParent = parent.parent,
              outerParent is TilingContainer || outerParent is Workspace,
              let index = outerParent.children.firstIndex(where: { $0 === parent })
        else { return nil }
        let outerTilingParent = outerParent as? TilingContainer
        self.outerBinding = BindingData(
            parent: outerParent,
            adaptiveWeight: outerTilingParent.map { parent.getWeight($0.orientation) } ?? 1,
            index: index,
        )
        self.outerChildren = outerParent.children
        self.outerChildWeightEdits = outerParent.children.map(\.weightEditGeneration)
        self.proportionCache = outerTilingParent?.adaptiveLayoutProportionCache
        self.layout = outerTilingParent?.layout
        self.orientation = outerTilingParent?.orientation
        if let outerTilingParent, outerTilingParent.layout == .tiles {
            self.outerChildWeights = outerParent.children.map { $0.getWeight(outerTilingParent.orientation) }
        } else {
            self.outerChildWeights = nil
        }
    }

    @MainActor
    func restore(
        parent: NonLeafTreeNodeObject,
        remainingChildren: [TreeNode],
        remainingChildWeights: [CGFloat],
        remainingChildWeightEdits: [Int],
        workspace: Workspace,
    ) -> Bool {
        let outerParent = outerBinding.parent
        guard let parent = parent as? TilingContainer,
              parent.children.isEmpty,
              remainingChildren.count == 1,
              remainingChildWeights.count == 1,
              outerParent is Workspace || outerParent.isBound,
              outerParent.nodeWorkspace === workspace
        else { return false }
        if let outerParent = outerParent as? TilingContainer {
            guard outerParent.layout == layout, outerParent.orientation == orientation else { return false }
        } else {
            guard outerParent === workspace else { return false }
        }

        // normalizeContainers replaces a single-child tiling parent with its child.
        let expectedChildren = outerChildren.flatMap { child in
            child === parent ? remainingChildren : [child]
        }
        guard outerParent.children.count == expectedChildren.count,
              zip(outerParent.children, expectedChildren).allSatisfy({ $0 === $1 })
        else { return false }

        if outerChildWeights != nil {
            let expectedEdits = zip(outerChildren, outerChildWeightEdits).flatMap { child, generation in
                child === parent ? remainingChildWeightEdits : [generation]
            }
            guard zip(outerParent.children, expectedEdits).allSatisfy({ child, generation in
                child.weightEditGeneration == generation
            }) else { return false }
        }

        parent.bind(to: outerBinding.parent, adaptiveWeight: outerBinding.adaptiveWeight, index: outerBinding.index)
        remainingChildren[0].bind(to: parent, adaptiveWeight: remainingChildWeights[0], index: 0)
        if let outerChildWeights, let orientation {
            for (child, weight) in zip(outerChildren, outerChildWeights) {
                child.setLayoutWeight(orientation, weight)
            }
        }
        (outerParent as? TilingContainer)?.adaptiveLayoutProportionCache = proportionCache
        return true
    }
}

/// Upstream keeps the root node and absorbs its sole container child's children during
/// normalization. Keep enough of that child to rebuild the former nested layout on fullscreen exit.
private struct AbsorbedRootChildRestorePoint {
    let child: TilingContainer
    let children: [TreeNode]
    let weights: [CGFloat]
    let mruChildren: [TreeNode]
    let rootLayout: Layout
    let rootOrientation: Orientation
    let absorbedLayout: Layout
    let absorbedOrientation: Orientation
    let childWeightEdits: [Int]
    let childProportionCache: AdaptiveLayoutProportionCache?

    @MainActor
    init?(parent: NonLeafTreeNodeObject) {
        guard let root = parent as? TilingContainer, root.isRootContainer,
              let child = root.children.singleOrNil() as? TilingContainer else { return nil }
        self.child = child
        self.children = child.children
        self.childWeightEdits = child.children.map(\.weightEditGeneration)
        self.childProportionCache = child.adaptiveLayoutProportionCache
        self.weights = child.children.map { $0.getWeight(child.orientation) }
        self.mruChildren = Array(child._mruChildren)
        self.rootLayout = root.layout
        self.rootOrientation = root.orientation
        self.absorbedLayout = child.layout
        self.absorbedOrientation = child.orientation
    }

    @MainActor
    func restore(parent: NonLeafTreeNodeObject, weight: CGFloat) -> Bool {
        guard let root = parent as? TilingContainer, root.isRootContainer,
              !child.isBound, child.children.isEmpty,
              root.layout == absorbedLayout, root.orientation == absorbedOrientation,
              root.children.count == children.count,
              zip(root.children, children).allSatisfy({ $0 === $1 }),
              zip(root.children, childWeightEdits).allSatisfy({ $0.weightEditGeneration == $1 }) else { return false }
        root.changeOrientation(rootOrientation)
        root.layout = rootLayout
        child.lifeStatus = .alive
        child.bind(to: root, adaptiveWeight: weight, index: 0)
        for (index, item) in children.enumerated() {
            item.bind(to: child, adaptiveWeight: weights[index], index: index)
        }
        for item in mruChildren.reversed() { item.markAsMostRecentChild() }
        child.adaptiveLayoutProportionCache = childProportionCache
        return true
    }
}

private struct MacosNativeFullscreenRestorePoint {
    let binding: BindingData
    let siblings: [TreeNode]
    let layout: Layout?
    let orientation: Orientation?
    let siblingWeights: [CGFloat]?
    let siblingAdaptiveWeights: [CGFloat]
    let siblingWeightEdits: [Int]
    let proportionCache: AdaptiveLayoutProportionCache?
    let flattenedParent: FlattenedParentRestorePoint?
    let absorbedRootChild: AbsorbedRootChildRestorePoint?

    @MainActor
    init(binding: BindingData) {
        self.binding = binding
        self.siblings = binding.parent.children
        self.siblingWeightEdits = binding.parent.children.map(\.weightEditGeneration)
        let tilingParent = binding.parent as? TilingContainer
        self.proportionCache = tilingParent?.adaptiveLayoutProportionCache
        self.layout = tilingParent?.layout
        self.orientation = tilingParent?.orientation
        let siblingAdaptiveWeights = tilingParent.map { parent in
            binding.parent.children.map { $0.getWeight(parent.orientation) }
        } ?? []
        self.siblingAdaptiveWeights = siblingAdaptiveWeights
        if let tilingParent, tilingParent.layout == .tiles {
            self.siblingWeights = siblingAdaptiveWeights
        } else {
            self.siblingWeights = nil
        }
        self.flattenedParent = FlattenedParentRestorePoint(parent: binding.parent)
        self.absorbedRootChild = AbsorbedRootChildRestorePoint(parent: binding.parent)
    }

    @MainActor
    func restore(window: Window, workspace: Workspace) -> Bool {
        let parent = binding.parent
        guard window.parent === workspace.macOsNativeFullscreenWindowsContainer else { return false }
        if !parent.isBound {
            guard flattenedParent?.restore(
                parent: parent,
                remainingChildren: siblings,
                remainingChildWeights: siblingAdaptiveWeights,
                remainingChildWeightEdits: siblingWeightEdits,
                workspace: workspace,
            ) == true else { return false }
        }
        if parent.isBound, parent.children != siblings,
           let childWeight = siblingAdaptiveWeights.singleOrNil()
        {
            _ = absorbedRootChild?.restore(parent: parent, weight: childWeight)
        }
        guard parent.isBound,
              parent.nodeWorkspace === workspace,
              parent.children.count == siblings.count,
              zip(parent.children, siblings).allSatisfy({ $0 === $1 })
        else { return false }

        if let tilingParent = parent as? TilingContainer {
            guard tilingParent.layout == layout, tilingParent.orientation == orientation else { return false }
            if let siblingWeights {
                guard zip(tilingParent.children, siblingWeightEdits).allSatisfy({ child, generation in
                    child.weightEditGeneration == generation
                }) else { return false }
                for (child, savedWeight) in zip(tilingParent.children, siblingWeights) {
                    child.setLayoutWeight(tilingParent.orientation, savedWeight)
                }
            }
        }

        window.bind(to: parent, adaptiveWeight: binding.adaptiveWeight, index: binding.index)
        (parent as? TilingContainer)?.adaptiveLayoutProportionCache = proportionCache
        return true
    }
}

@MainActor
func normalizeLayoutReason() async throws {
    for workspace in Workspace.all {
        let windows: [Window] = workspace.allLeafWindowsRecursive
        try await _normalizeLayoutReason(workspace: workspace, windows: windows)
    }
    for window in macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self) {
        try await _normalizeLayoutReason(workspace: unminimizeWorkspace(for: window), windows: [window])
    }
    try await validateStillPopups()
}

private let macosMinimizedFromWorkspaceKey = TreeNodeUserDataKey<String>(key: "macosMinimizedFromWorkspace")

/// Park a window that macOS minimized, remembering its workspace so it comes back to the same place
@MainActor func bindToMacosMinimizedContainer(_ window: Window) {
    if let workspace = window.nodeWorkspace {
        window.putUserData(key: macosMinimizedFromWorkspaceKey, data: workspace.name)
    }
    window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
}

/// A window restored from the Dock goes back to the workspace it was minimized from. If that workspace is
/// no longer shown, it goes to the workspace now shown on the same monitor: a window on a hidden workspace
/// stays off-screen, and while its app has another visible window macOS's focus on it isn't adopted
/// (isActivationArtifact), so its workspace would never come up. The global focus (often another monitor
/// than the Dock click) is the fallback for a window minimized without a known workspace.
@MainActor private func unminimizeWorkspace(for window: Window) -> Workspace {
    guard let name = window.getUserData(key: macosMinimizedFromWorkspaceKey),
          let workspace = Workspace.all.first(where: { $0.name == name })
    else { return globalFocus.workspace }
    return workspace.isVisible ? workspace : workspace.workspaceMonitorInfo.visibleWorkspace
}

enum PopupRevalidation: Equatable {
    case promote
    case keep
    case keepAndRetry
}

/// A window taken for a popup becomes a window once the heuristic says so. On a timeout it stays a popup until
/// the app answers: promoting it, or keeping it for good, would both be a guess that sticks (upstream 2a0035f5)
func popupRevalidation(isWindow: ResOrTimeout<Bool>) -> PopupRevalidation {
    switch isWindow {
        case .succ(true): .promote
        case .succ(false): .keep
        case .timeout: .keepAndRetry
    }
}

@MainActor private func validateStillPopups() async throws {
    for node in macosPopupWindowsContainer.children {
        let popup = (node as! MacWindow)
        let windowLevel = try await popup.getWindowLevel(.cancellable)
        switch popupRevalidation(isWindow: try await popup.isWindowHeuristic(windowLevel, .cancellable)) {
            case .promote: break
            case .keep: continue
            case .keepAndRetry:
                scheduleEnumerationRetry(.window(popup.windowId))
                continue
        }
        guard case .succ = try await popup.relayoutWindow(on: globalFocus.workspace, .cancellable) else {
            scheduleEnumerationRetry(.window(popup.windowId))
            continue
        }
        if try await !restorePersistedPlacementIfNeeded(newlyDetectedWindow: popup) {
            await runOnWindowDetected(ifConventional: popup)
        }
    }
}

@MainActor private func _normalizeLayoutReason(workspace: Workspace, windows: [Window]) async throws {
    for window in windows where window.lifeStatus == .alive {
        // A timed out read decides nothing this pass. Read as "no", it would take a window that macOS still has in
        // native fullscreen or minimized out of its container: the fullscreen restore point would be spent, and a
        // window minimized again would lose the workspace it came from
        guard case .succ(let state) = try await readMacosNativeState(window) else {
            scheduleEnumerationRetry(.window(window.windowId))
            continue
        }
        let (isMacosFullscreen, isMacosMinimized) = (state.isFullscreen, state.isMinimized)
        let isMacosWindowOfHiddenApp = !isMacosFullscreen && !isMacosMinimized &&
            !config.automaticallyUnhideMacosHiddenApps && window.macAppUnsafe.nsApp.isHidden
        switch window.layoutReason {
            case .standard:
                guard let parent = window.windowParentCases else { continue }
                switch true {
                    case isMacosFullscreen:
                        enterMacOsNativeFullscreen(window: window, workspace: workspace)
                    case isMacosMinimized:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        bindToMacosMinimizedContainer(window)
                    case isMacosWindowOfHiddenApp:
                        window.layoutReason = .macos(prevParentKind: parent.kind)
                        window.bind(to: workspace.macOsNativeHiddenAppsWindowsContainer, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
                    default: break
                }
            case .macos(let prevParentKind):
                if !isMacosFullscreen && !isMacosMinimized && !isMacosWindowOfHiddenApp {
                    try await exitMacOsNativeUnconventionalState(window: window, prevParentKind: prevParentKind, workspace: workspace, .cancellable)
                }
        }
    }
}

@MainActor private func readMacosNativeState(_ window: Window) async throws -> ResOrTimeout<(isFullscreen: Bool, isMinimized: Bool)> {
    guard case .succ(let isFullscreen) = try await window.isMacosFullscreenOrTimeout(.cancellable) else { return .timeout }
    if isFullscreen { return .succ((isFullscreen: true, isMinimized: false)) }
    return try await window.isMacosMinimizedOrTimeout(.cancellable).map { (isFullscreen: false, isMinimized: $0) }
}

@MainActor
func enterMacOsNativeFullscreen(window: Window, workspace: Workspace) {
    guard let parent = window.windowParentCases else { return }
    window.layoutReason = .macos(prevParentKind: parent.kind)
    let binding = window.bind(
        to: workspace.macOsNativeFullscreenWindowsContainer,
        adaptiveWeight: WEIGHT_DOESNT_MATTER,
        index: INDEX_BIND_LAST,
    ).orDie()
    window.putUserData(
        key: macosNativeFullscreenRestorePointKey,
        data: MacosNativeFullscreenRestorePoint(binding: binding),
    )
}

@MainActor
func exitMacOsNativeUnconventionalState(
    window: Window,
    prevParentKind: WindowParentCases.Kind,
    workspace: Workspace,
    _ cm: CancellationMode,
) async throws {
    window.layoutReason = .standard
    if window.cleanUserData(key: macosNativeFullscreenRestorePointKey)?.restore(window: window, workspace: workspace) == true {
        return
    }
    var relayoutResult: ResOrTimeout<Void> = .succ(())
    switch prevParentKind {
        case .floatingWindowsContainer:
            window.bindAsFloatingWindow(to: workspace)
        case .tilingContainer:
            relayoutResult = try await window.relayoutWindow(on: workspace, cm, forceTile: true)
        case .macosPopupWindowsContainer: // Since the window was minimized/fullscreened it was mistakenly detected as popup. Relayout the window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
        case .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer: // wtf case, should never be possible. But If encounter it, let's just re-layout window
            relayoutResult = try await window.relayoutWindow(on: workspace, cm)
    }
    if case .timeout = relayoutResult {
        // The window is still where macOS parked it. Keep the reason, so that the next normalization exits again.
        // A window parked in the minimized container keeps the workspace it was minimized from (user data)
        window.layoutReason = .macos(prevParentKind: prevParentKind)
        scheduleEnumerationRetry(.window(window.windowId))
    }
}
