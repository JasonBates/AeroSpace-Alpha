import Common
import Foundation

@MainActor
func normalizeLayoutReason(skipping timedOut: Set<pid_t> = []) async throws {
    // An app retry is already scheduled. Preserve its native state for this
    // pass instead of waiting for another timeout per window on the same worker.
    for workspace in Workspace.all {
        let windows = workspace.allLeafWindowsRecursive
        try await _normalizeLayoutReason(workspace: workspace, windows: windows, skipping: timedOut)
    }
    for window in macosMinimizedWindowsContainer.children.filterIsInstance(of: Window.self) where !timedOut.contains(window.app.pid) {
        try await _normalizeLayoutReason(workspace: unminimizeWorkspace(for: window), windows: [window])
    }
    try await validateStillPopups(skipping: timedOut)
}

@MainActor private func validateStillPopups(skipping timedOut: Set<pid_t>) async throws {
    for node in macosPopupWindowsContainer.children {
        let popup = (node as! MacWindow)
        if timedOut.contains(popup.app.pid) { continue }
        let windowLevel = try await popup.getWindowLevel(.cancellable)
        switch popupRevalidation(isWindow: try await popup.isWindowHeuristic(windowLevel, .cancellable)) {
            case .promote: break
            case .keep: continue
            case .keepAndRetry:
                scheduleEnumerationRetry(.window(popup.windowId))
                continue
        }
        guard case .res = try await popup.relayoutWindow(on: globalFocus.workspace, .cancellable) else {
            scheduleEnumerationRetry(.window(popup.windowId))
            continue
        }
        if try await !restorePersistedPlacementIfNeeded(newlyDetectedWindow: popup) {
            await runOnWindowDetected(ifConventional: popup)
        }
    }
}

@MainActor private func _normalizeLayoutReason(workspace: Workspace, windows: [Window], skipping timedOut: Set<pid_t> = []) async throws {
    let cm = CancellationMode.cancellable
    let liveWindows = windows.filter { $0.lifeStatus == .alive && !timedOut.contains($0.app.pid) }
    let states = try await liveWindows.mapConcurrentlyOnMain(cm) { try await $0.getMacosWindowNativeState(cm) }
    for (window, result) in zip(liveWindows, states) {
        guard let state = confirmedNativeState(result, for: window, in: workspace) else { continue }
        let isMacosFullscreen = state == .nativeFullscreen
        let isMacosMinimized = state == .nativeMinimized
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

@MainActor
func exitMacOsNativeUnconventionalState(
    window: Window,
    prevParentKind: WindowParentCases.Kind,
    workspace: Workspace,
    _ cm: CancellationMode,
) async throws {
    window.layoutReason = .standard
    if restoreNativeFullscreenPlacement(of: window, in: workspace) {
        return
    }
    var relayoutResult: ResOrTimeout<Void> = .res(())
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
