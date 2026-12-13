import AppKit
import Common

@MainActor
private var resizeWithMouseTask: Task<(), any Error>? = nil

@MainActor
private var resizeGesture: ResizeGesture?
@MainActor
private var invalidatedWindowId: OpaqueWindowId?

func resizedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let nativeWindowId = ax.containingNativeWindowId().valueOrNil
    let pid = axTaskLocalAppThreadToken.orDie().pid
    Task.startUnstructured { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        guard let nativeWindowId,
              let window = Window.get(byNativeId: nativeWindowId, pid: pid),
              let target = try await mouseDragTarget(window)
        else {
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        resizeWithMouseTask?.cancel()
        resizeWithMouseTask = Task.startUnstructured {
            try checkCancellation(.cancellable)
            try await runLightSession(.ax(notif), token) {
                try await resizeWithMouse(window, target: target)
            }
        }
    }
}

/// The final floating drop can read AX and rebind a window. Keep those changes inside
/// a session without interrupting a full refresh for every ordinary mouse click.
@MainActor
func finishMouseManipulation() async throws {
    guard currentlyManipulatedWithMouseWindowId != nil || invalidatedWindowId != nil else { return }
    try await desktopSessions.runInteractive { try await resetManipulatedWithMouseIfPossible() }
}

@MainActor
func resetManipulatedWithMouseIfPossible() async throws {
    guard let windowId = currentlyManipulatedWithMouseWindowId ?? invalidatedWindowId else { return }
    currentlyManipulatedWithMouseWindowId = nil
    resizeGesture = nil
    invalidatedWindowId = nil
    defer {
        if !isUnitTest {
            scheduleCancellableCompleteRefreshSession(.resetManipulatedWithMouse, optimisticallyPreLayoutWorkspaces: true)
        }
    }
    // A dropped floating window belongs to the monitor it was dropped on. The rebinding during the
    // drag (moveWithMouse) can lag behind the pointer, and the refresh scheduled on exit would then lay the window
    // out on the monitor of its stale workspace.
    if let window = Window.get(byId: windowId) {
        if window.parent is TilingContainer {
            window.lastAppliedLayoutPhysicalRect = nil
        }
        if window.isFloating {
            try await window.bindFloatingWindowToMonitorUnderCenter()
        }
    }
}

@MainActor
func cancelResizeWithMouseGesture(for workspace: Workspace) {
    guard let windowId = currentlyManipulatedWithMouseWindowId,
          Window.get(byId: windowId)?.nodeWorkspace === workspace
    else { return }
    resizeWithMouseTask?.cancel()
    resizeWithMouseTask = nil
    resizeGesture = nil
    currentlyManipulatedWithMouseWindowId = nil
    // Refuse any already queued AX notification from the cancelled gesture. The
    // normal mouse-release cleanup clears this before a new gesture starts.
    invalidatedWindowId = windowId
}

@MainActor
func currentResizeAnchor(for workspace: Workspace) -> WorkspaceResizeAnchor? {
    guard let resizeGesture, currentlyManipulatedWithMouseWindowId == resizeGesture.window.windowId else { return nil }
    return resizeGesture.anchor(for: workspace)
}

@MainActor
func resizeWithMouse(_ window: Window, target: MouseDragTarget? = nil) async throws {
    let target = target ?? MouseDragTarget(window)
    guard target.canApply(window, buttonDown: isUnitTest || isLeftMouseButtonDown) else { return }
    resetClosedWindowsCache()
    switch window.windowParentCases {
        case nil: return
        case .floatingWindowsContainer, .macosMinimizedWindowsContainer, .macosFullscreenWindowsContainer,
             .macosPopupWindowsContainer, .macosHiddenAppsWindowsContainer:
            return // Nothing to do for floating, or unconventional windows
        case .tilingContainer:
            if let workspace = window.nodeWorkspace, FocusMode.shared.workspaceName == workspace.name {
                cancelResizeWithMouseGesture(for: workspace)
                // Focus Mode is a reversible view. Ignore native sizing and let layout restore its frame.
                return
            }
            let rect = try await window.getAxRect(.cancellable)
            guard target.canApply(window, buttonDown: isUnitTest || isLeftMouseButtonDown), let rect else { return }
            applyMouseResize(window, rect)
    }
}

@MainActor
private func applyMouseResize(_ window: Window, _ observed: Rect) {
    guard let workspace = window.nodeWorkspace else { return }
    if FocusMode.shared.workspaceName == workspace.name {
        cancelResizeWithMouseGesture(for: workspace)
        return
    }
    guard let baseline = window.lastAppliedLayoutPhysicalRect else { return }
    let isNew = currentlyManipulatedWithMouseWindowId != window.windowId
    currentlyManipulatedWithMouseWindowId = window.windowId
    guard invalidatedWindowId != window.windowId else { return }
    if isNew || resizeGesture?.window !== window {
        invalidatedWindowId = nil
        resizeGesture = ResizeGesture(window)
    }
    for correction in resizeGesture?.apply(observed, baseline: baseline, in: workspace) ?? [] {
        window.setAxFrame(correction.topLeftCorner, correction.size, reason: .resize)
    }
}
