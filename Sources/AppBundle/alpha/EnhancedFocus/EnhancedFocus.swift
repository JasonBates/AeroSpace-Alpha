import AppKit
import Common

@MainActor private var nativeFocus = NativeFocusPolicy()

/// A click or a command that leaves the workspace cancels the hold immediately.
@MainActor var workspaceFocusHold: WorkspaceFocusHold? {
    get { nativeFocus.hold }
    set { nativeFocus.hold = newValue }
}

@MainActor func updateFocusCache(_ nativeFocused: Window?) {
    if nativeFocused?.parent is MacosPopupWindowsContainer { return }
    if let nativeFocused, nativeFocused.lifeStatus != .alive {
        nativeFocus.invalidateReading()
        return
    }
    let id = nativeFocused?.windowId
    // Resolving a workspace can create a container. Only sample it for an active hold.
    let now = Date.now
    let checkingHold = nativeFocus.hold?.hasExpired(at: now) == false
    let action = nativeFocus.observe(
        id,
        currentWorkspace: checkingHold && id != nil ? globalFocus.workspace.name : nil,
        nativeWorkspace: checkingHold ? nativeFocused?.visualWorkspace?.name : nil,
        aeroSpaceIsFrontmost: checkingHold && id == nil && NSWorkspace.shared.frontmostApplication?.processIdentifier == myPid,
        now: now,
    )
    switch action {
        case .unchanged: break
        case .keepWorkspace:
            _ = WindowTrace.begin(.keepWorkspace, id, outcome: .skipped)
            if let window = globalFocus.windowOrNil {
                window.nativeFocus()
            } else {
                takeKeystrokesForEmptyWorkspace()
            }
        case .considerAdoption:
            // A minimized window may not have a visual workspace yet. Retry it when
            // normalization has put it back into the tree.
            if let nativeFocused, isActivationArtifact(nativeFocused) {
                _ = WindowTrace.begin(.ignoreParkedFocus, id, outcome: .skipped)
                nativeFocus.acknowledge(id)
            } else if nativeFocused?.focusWindow() ?? true {
                nativeFocus.acknowledge(id)
            }
    }
    (nativeFocused?.app as? MacApp)?.lastFocusedNativeWindowOpaqueId = id
}

/// Starts the hold when the window leaving the tree is the focused, ordinary window of its workspace,
/// whether it closed or was taken for a native tab switched away from. A native fullscreen window is left
/// out: leaving it is a Space change the native tab check can't tell from a closed window.
@MainActor func workspaceFocusHold(forLeaving window: Window, now: Date = .now) -> WorkspaceFocusHold? {
    guard globalFocus.windowOrNil == window, window.parent is TilingContainer || window.parent is FloatingWindowsContainer,
          let workspace = window.nodeWorkspace
    else { return nil }
    return WorkspaceFocusHold(workspaceName: workspace.name, since: now)
}

/// A held workspace the close left empty has no window to give the keystrokes to, and the window macOS keyed is
/// parked on another workspace: a second Cmd-W would close one of its tabs unseen. AeroSpace takes them itself. It
/// has no window that can become key, and its app menu has no Quit or Hide shortcut (AeroSpaceApp), so keystrokes go
/// nowhere until the user picks a window. AeroSpace ignores itself as the frontmost app, so its focus stays put.
@MainActor func takeKeystrokesForEmptyWorkspace() {
    if isUnitTest || serverArgs.isReadOnly { return }
    NSRunningApplication.current.activateForFocus()
}

@MainActor func hasFocusSettledOnHeldWorkspace(_ nativeFocused: Window?, hold: WorkspaceFocusHold?, aeroSpaceIsFrontmost: Bool) -> Bool {
    hold?.hasSettled(
        windowId: nativeFocused?.windowId,
        workspace: nativeFocused?.visualWorkspace?.name,
        aeroSpaceIsFrontmost: aeroSpaceIsFrontmost,
    ) == true
}

@MainActor func isPulledOffHeldWorkspace(_ nativeFocused: Window, hold: WorkspaceFocusHold?, now: Date = .now) -> Bool {
    hold?.rejects(currentWorkspace: globalFocus.workspace.name, nativeWorkspace: nativeFocused.visualWorkspace?.name, now: now) == true
}

/// Upstream PR #2280. When an app with windows on two monitors is activated, macOS may make one of
/// its off-screen windows (parked, on an invisible workspace) the key window. That window cannot
/// have been clicked, so adopting the focus would pull its workspace onto its monitor for no reason.
///
/// Narrowed from the PR: a window on an invisible workspace is ignored only while the same app has
/// a window on a visible workspace. If nothing of the app is visible, the user asked for it
/// (Cmd-Tab, a Dock click, a notification), and its workspace must come up as before.
@MainActor func isActivationArtifact(_ nativeFocused: Window) -> Bool {
    if nativeFocused.visualWorkspace?.isVisible != false { return false }
    let pid = nativeFocused.app.pid
    return Workspace.all.contains { workspace in
        workspace.isVisible && workspace.allInhabitedLeafWindowsRecursive.contains { $0.app.pid == pid }
    }
}
