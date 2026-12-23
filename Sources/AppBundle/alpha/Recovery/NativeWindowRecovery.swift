import Common

private let macosMinimizedFromWorkspaceKey = TreeNodeLocal<String>()
private let macosMinimizedFromMonitorKey = TreeNodeLocal<Point>()

/// Park a window that macOS minimized, remembering its workspace so it comes back to the same place
@MainActor func bindToMacosMinimizedContainer(_ window: Window) {
    if let workspace = window.nodeWorkspace {
        window.putUserData(key: macosMinimizedFromWorkspaceKey, data: workspace.name)
        window.putUserData(key: macosMinimizedFromMonitorKey, data: workspace.workspaceMonitorInfo.rect.topLeftCorner)
    }
    window.bind(to: macosMinimizedWindowsContainer, adaptiveWeight: 1, index: INDEX_BIND_LAST)
}

/// A window restored from the Dock goes back to the workspace it was minimized from. If that workspace is
/// no longer shown, it goes to the workspace now shown on the same monitor: a window on a hidden workspace
/// stays off-screen, and while its app has another visible window macOS's focus on it isn't adopted
/// (isActivationArtifact), so its workspace would never come up. If the workspace was garbage-collected while
/// the window was in the Dock (it was its last window), the window goes to what its monitor shows now. The global
/// focus (often another monitor than the Dock click) is the fallback for a window minimized without a known place.
@MainActor func unminimizeWorkspace(for window: Window) -> Workspace {
    if let name = window.getUserData(key: macosMinimizedFromWorkspaceKey),
       let workspace = Workspace.all.first(where: { $0.name == name })
    {
        return workspace.isVisible ? workspace : workspace.workspaceMonitorInfo.visibleWorkspace
    }
    if let point = window.getUserData(key: macosMinimizedFromMonitorKey),
       let monitor = globalUnsortedMonitorInfos.first(where: { $0.rect.topLeftCorner == point })
    {
        return monitor.visibleWorkspace
    }
    return globalFocus.workspace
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
        case .res(true): .promote
        case .res(false): .keep
        case .timeout: .keepAndRetry
    }
}

/// A concurrent state read may outlive its window or the workspace selected for a Dock restore.
@MainActor
func confirmedNativeState(
    _ result: ResOrTimeout<MacosWindowNativeState>,
    for window: Window,
    in workspace: Workspace,
) -> MacosWindowNativeState? {
    guard window.lifeStatus == .alive else { return nil }
    if window.parent === macosMinimizedWindowsContainer {
        guard unminimizeWorkspace(for: window) === workspace else { return nil }
    } else if window.nodeWorkspace !== workspace {
        return nil
    }
    guard case .res(let state) = result else {
        // Preserve the current container and restore point until the app answers.
        scheduleEnumerationRetry(.window(window.windowId))
        return nil
    }
    if state == .normal { window.nativeStateResponded() }
    return state
}
