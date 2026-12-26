import AppKit
import Common

@MainActor private var nativeFocus = NativeFocusPolicy()

/// A click or a command that leaves the workspace cancels the hold immediately.
@MainActor var workspaceFocusHold: WorkspaceFocusHold? {
    get { nativeFocus.hold }
    set { nativeFocus.hold = newValue }
}

@MainActor func updateFocusCache(_ nativeFocused: Window?, forActivation: Bool = false) {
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
            let previous = forActivation ? nil : nativeFocus.lastAdoptedWindowId
            if let nativeFocused, isActivationArtifact(nativeFocused, switchingFrom: previous) {
                _ = WindowTrace.begin(.ignoreParkedFocus, id, outcome: .skipped)
                nativeFocus.acknowledge(id, adopted: false)
                // The app moved the keyboard to a window nobody can see. Give it back.
                if let source = switchSource(to: nativeFocused, from: previous), isParkingEcho(nativeFocused, now: now) {
                    source.nativeFocus()
                }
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
    // The ordinary cooperative activation request can be refused while the app
    // that just lost a window still has a parked sibling keyed. Only take focus
    // for the empty workspace protected by the close hold.
    NSApp.activate(ignoringOtherApps: true)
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

/// On app activation macOS can key a parked sibling instead of a visible window (#2280).
/// The Window menu produces the same reading within an already active app. Follow that
/// switch only when macOS and Alpha previously agreed on a still-visible source window.
/// A command can change Alpha's focus before macOS has activated the requested app.
@MainActor func isActivationArtifact(_ nativeFocused: Window, switchingFrom previous: OpaqueWindowId? = nil) -> Bool {
    if nativeFocused.visualWorkspace?.isVisible != false { return false }
    if switchSource(to: nativeFocused, from: previous) != nil, !isParkingEcho(nativeFocused) { return false }
    // Cmd-Tab, Dock and notification clicks must still reveal an entirely hidden app.
    let pid = nativeFocused.app.pid
    return Workspace.all.contains { workspace in
        workspace.isVisible && workspace.allInhabitedLeafWindowsRecursive.contains { $0.app.pid == pid }
    }
}

/// The visible window the user could have switched from within the same app, if macOS and Alpha agreed on it.
@MainActor private func switchSource(to nativeFocused: Window, from previous: OpaqueWindowId?) -> Window? {
    guard let previous, let source = globalFocus.windowOrNil,
          source.windowId == previous, source.app === nativeFocused.app,
          source.lifeStatus == .alive, source.layoutReason == .standard,
          source.nodeWorkspace?.isVisible == true, !source.isHiddenInCorner else { return nil }
    return source
}

/// Comet keys a window about 0.13 s after Alpha parks it. That is a response to the move, not a choice. Following
/// it would park the other window, which then does the same, and the two workspaces would alternate forever.
@MainActor func isParkingEcho(_ window: Window, now: Date = .now) -> Bool {
    window.parkedAt.map { $0.distance(to: now) < 1 } == true
}
