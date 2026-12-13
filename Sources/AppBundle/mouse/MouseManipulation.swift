import Common

/// Only one button gesture can own a window at a time. A cancelled gesture
/// still owns its queued notifications until the corresponding mouse-up.
@MainActor
enum MouseResizeSession {
    private enum State {
        case idle
        case resizing(ResizeGesture)
        case cancelled(OpaqueWindowId)
    }

    private static var state = State.idle
    private static var task: Task<Void, any Error>?

    static func schedule(_ operation: @escaping @MainActor () async throws -> Void) {
        task?.cancel()
        task = Task.startUnstructured { try await operation() }
    }

    /// Check this on both sides of a native read. Entering Focus Mode during
    /// the read must leave the underlying split intact.
    static func workspace(for window: Window) -> Workspace? {
        guard window.parent is TilingContainer, let workspace = window.nodeWorkspace else { return nil }
        if FocusMode.shared.workspaceName == workspace.name {
            cancel(for: workspace)
            return nil
        }
        return workspace
    }

    static func corrections(for window: Window, observed: Rect, in workspace: Workspace) -> [Rect] {
        guard let baseline = window.lastAppliedLayoutPhysicalRect else { return [] }
        let continuing = currentlyManipulatedWithMouseWindowId == window.windowId
        currentlyManipulatedWithMouseWindowId = window.windowId
        switch state {
            case .cancelled(let id) where id == window.windowId:
                return []
            case .resizing(let gesture) where continuing && gesture.window === window:
                return gesture.apply(observed, baseline: baseline, in: workspace)
            default:
                let gesture = ResizeGesture(window)
                state = .resizing(gesture)
                return gesture.apply(observed, baseline: baseline, in: workspace)
        }
    }

    fileprivate static func cancel(for workspace: Workspace) {
        guard let id = currentlyManipulatedWithMouseWindowId,
              Window.get(byId: id)?.nodeWorkspace === workspace else { return }
        task?.cancel()
        task = nil
        state = .cancelled(id)
        currentlyManipulatedWithMouseWindowId = nil
    }

    fileprivate static func anchor(for workspace: Workspace) -> WorkspaceResizeAnchor? {
        guard case .resizing(let gesture) = state,
              currentlyManipulatedWithMouseWindowId == gesture.window.windowId else { return nil }
        return gesture.anchor(for: workspace)
    }

    /// Move gestures share the release path but never create a resize baseline.
    fileprivate static var pendingWindowId: OpaqueWindowId? {
        if let id = currentlyManipulatedWithMouseWindowId { return id }
        if case .cancelled(let id) = state { return id }
        return nil
    }

    fileprivate static func release() -> OpaqueWindowId? {
        guard let id = pendingWindowId else { return nil }
        state = .idle
        currentlyManipulatedWithMouseWindowId = nil
        return id
    }
}

@MainActor
func cancelResizeWithMouseGesture(for workspace: Workspace) {
    MouseResizeSession.cancel(for: workspace)
}

@MainActor
func currentResizeAnchor(for workspace: Workspace) -> WorkspaceResizeAnchor? {
    MouseResizeSession.anchor(for: workspace)
}

/// The final floating drop can read AX and rebind a window. Keep those changes inside
/// a session without interrupting a full refresh for every ordinary mouse click.
@MainActor
func finishMouseManipulation() async throws {
    guard MouseResizeSession.pendingWindowId != nil else { return }
    try await desktopSessions.runInteractive { try await resetManipulatedWithMouseIfPossible() }
}

@MainActor
func resetManipulatedWithMouseIfPossible() async throws {
    guard let windowId = MouseResizeSession.release() else { return }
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
