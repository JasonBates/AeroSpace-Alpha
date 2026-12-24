import AppKit
import Common

@MainActor
let desktopSessions = DesktopSessionCoordinator()
@MainActor var activeRefreshTask: Task<Void, Never>? { desktopSessions.active }

enum EarlyLayout {
    case none
    case always
    case activation(pid_t?)
}

@MainActor private var pendingTileActivation: TileActivation?

@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    earlyLayout: EarlyLayout = .none,
    request: DesktopSessionCoordinator.Request = .event,
) {
    desktopSessions.schedule(request) {
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            earlyLayout: earlyLayout,
        )
    }
}

/// Keep the initial inventory, restoration and startup callbacks in one session.
/// Never wait for a second turn while already holding the first one.
@MainActor
func runStartupSession(_ afterRestore: @MainActor (Bool) async -> Void) async throws {
    try await desktopSessions.runInteractive {
        loadPersistedLayoutAtStartup()
        await runHeavyCompleteRefreshSession(.startup, assumeCancellable: false, layoutWorkspaces: false)
        let restored = await restorePersistedLayoutAtStartup()
        // Let startup enumeration use the default six-second AX timeout. Switching earlier can
        // exclude slow apps from the one-shot restore. All subsequent reads use one second.
        AXUIElementSetMessagingTimeout(AXUIElementCreateSystemWide(), 1)
        try await performLightSession(.startup) { await afterRestore(restored) }
    }
}

@MainActor
private func runHeavyCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    assumeCancellable: Bool,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    earlyLayout: EarlyLayout = .none,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !TrayMenuModel.shared.isEnabled { return }
    refreshRetries.sessionStarted()
    let res = await Result {
        try await $refreshSessionEvent.withValue(event) {
            let activating = if case .activation = earlyLayout { true } else { false }
            let observed = try await syncFocusFromMacOs(.cancellable, forActivation: activating)

            // Always reconcile and lay out after enumeration. Only the optional
            // first pass can be redundant for a tile already visible at activation.
            if shouldLayoutWorkspaces {
                switch earlyLayout {
                    case .none: break
                    case .always: try await layoutWorkspaces()
                    case .activation(let pid):
                        let handoff = pendingTileActivation
                        pendingTileActivation = nil
                        if !canSkipActivationLayout(pid: pid, observed: observed, handoff: handoff, mouseDown: isLeftMouseButtonDown) {
                            try await layoutWorkspaces()
                        }
                }
            }

            await refreshModel_nonCancellable()
            let timedOut = try await refresh(background: assumeCancellable)
            gcMonitors()

            updateTrayText()
            SecureInputPanel.shared.refresh()
            try await normalizeLayoutReason(skipping: timedOut)
            if shouldLayoutWorkspaces { try await layoutWorkspaces() }
        }
    }
    switch res {
        case .success(()):
            if shouldLayoutWorkspaces {
                assert(desktopBindingsAreConsistent(
                    workspaces: Workspace.all,
                    parked: macosMinimizedWindowsContainer.allLeafWindowsRecursive + macosPopupWindowsContainer.allLeafWindowsRecursive,
                    registered: MacWindow.allWindows,
                ))
            }
            savePersistedLayoutIfChanged()
        case .failure(let err as CancellationError): check(assumeCancellable, "Non cancellable refresh session was canceled: \(err) (\(type(of: err)))")
        case .failure(let err): die("Illegal error: \(err)")
    }
    refreshRetries.sessionEnded(completed: (try? res.get()) != nil)
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _ token: RunSessionGuard,
    body: @MainActor () async throws -> T,
) async throws -> T {
    try await desktopSessions.runInteractive {
        // An earlier command may have disabled management while this one waited.
        if case .requiresEnabled = token, !TrayMenuModel.shared.isEnabled { throw CancellationError() }
        return try await performLightSession(event, body: body)
    }
}

/// Called inside the interactive session, after any queued config changes.
@MainActor
func performHotkey(_ commands: Shell<any Command>) async throws {
    guard TrayMenuModel.shared.isEnabled else { throw CancellationError() }
    if case .cmd(let command as FocusCommand) = commands, case .direction = command.args.target,
       case .empty = config.onFocusChanged
    {
        try await performLightSession(.hotkeyBinding, action: .directionalFocus) {
            _ = await command.run(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut)
        }
    } else {
        // A lone layout shortcut runs Shell's cache reset and model refresh.
        // Chained commands and callbacks keep their usual final refresh.
        let action: LightSessionAction = if case .cmd(is LayoutCommand) = commands { .layout } else { .standard }
        try await performLightSession(.hotkeyBinding, action: action) {
            _ = await commands.run(.defaultEnv, .emptyStdin)
        }
    }
}

private enum LightSessionAction { case standard, directionalFocus, layout }

@MainActor
private func performLightSession<T>(
    _ event: RefreshSessionEvent,
    action: LightSessionAction = .standard,
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    return try await $refreshSessionEvent.withValue(event) {
        pendingTileActivation = nil
        _ = try await syncFocusFromMacOs(.cancellable)
        let focusBefore = globalFocus.windowOrNil

        await refreshModel_nonCancellable()
        let displays = action == .directionalFocus ? VisibleTileDisplays() : nil
        let result = try await body()
        if action != .layout { await refreshModel_nonCancellable() }

        let focusAfter = globalFocus.windowOrNil

        // Cross-display focus can go first, but still run the full layout below.
        // Only siblings can defer layout and omit a confirmed activation pass.
        let siblings = action == .directionalFocus && canDeferTileLayout(from: focusBefore, to: focusAfter)
        let immediate = siblings || displays?.canHandOff(from: focusBefore, to: focusAfter) == true
        if immediate, let focusBefore, let focusAfter {
            if siblings { pendingTileActivation = TileActivation(from: focusBefore, to: focusAfter) }
            focusAfter.nativeFocus()
        }
        updateTrayText()
        SecureInputPanel.shared.refresh()
        if !event.isFocusFollowsMouse && !siblings { try await layoutWorkspaces() }
        if !immediate && focusBefore != focusAfter {
            focusAfter?.nativeFocus() // syncFocusToMacOs
        }
        if !event.isFocusFollowsMouse { scheduleCancellableCompleteRefreshSession(event) }
        return result
    }
}

// Upstream #2484, restricted to settled tiles. An invalid keyboard hint
// must still force the normal two passes, as must an ignored focus change.
@MainActor
func canSkipActivationLayout(
    pid: pid_t?, observed: (window: Window, wasVisible: Bool)?, handoff: TileActivation?, mouseDown: Bool,
) -> Bool {
    guard let observed, observed.wasVisible else { return false }
    if let handoff { return handoff.matches(pid: pid, observed: observed.window, mouseDown: mouseDown) }
    let target = observed.window
    guard !mouseDown, workspaceFocusHold == nil, target.app.pid == pid,
          globalFocus.windowOrNil === target, let workspace = visibleTileWorkspace(target) else { return false }
    // A newly focused tile may still be covered by its fullscreen sibling.
    // Restore the sibling before waiting for other apps to report their windows.
    return !workspace.rootTilingContainer.allLeafWindowsRecursive.contains(where: \.isFullscreen)
}

/// One short-lived hint for a cross-app handoff. Never retain the windows or
/// reuse a frame observation. Late activations take the ordinary two passes.
@MainActor
struct TileActivation {
    private weak var source: Window?
    private weak var target: Window?
    private let nativeId: UInt32
    private let generation: Int
    private let revision: Int
    private let deadline: ContinuousClock.Instant

    init?(from source: Window, to target: Window, now: ContinuousClock.Instant = .now) {
        guard source.app.pid != target.app.pid, let nativeId = target.nativeWindowId else { return nil }
        self.source = source
        self.target = target
        self.nativeId = nativeId
        generation = target.nativeGeometryGeneration
        revision = target.frameWriteRevision
        deadline = now.advanced(by: .milliseconds(250))
    }

    func matches(pid: pid_t?, observed: Window?, mouseDown: Bool, now: ContinuousClock.Instant = .now) -> Bool {
        guard !mouseDown, now < deadline, let target, target.app.pid == pid,
              observed === target, globalFocus.windowOrNil === target, workspaceFocusHold == nil,
              target.nativeWindowId == nativeId, target.nativeGeometryGeneration == generation,
              target.frameWriteRevision == revision else { return false }
        return canDeferTileLayout(from: source, to: target)
    }
}

@MainActor
private func visibleTileWorkspace(_ window: Window) -> Workspace? {
    guard let root = window.parent as? TilingContainer, root.layout == .tiles,
          let workspace = root.parent as? Workspace, workspace.isVisible,
          !FocusMode.shared.isActive, currentlyManipulatedWithMouseWindowId == nil,
          window.lifeStatus == .alive, window.layoutReason == .standard, !window.isFullscreen,
          !window.isAwaitingOnWindowDetected, !window.isHiddenInCorner,
          window.lastAppliedLayoutPhysicalRect != nil else { return nil }
    return workspace
}

@MainActor
func canDeferTileLayout(from source: Window?, to target: Window?) -> Bool {
    guard let source, let target, source !== target, source.parent === target.parent else { return false }
    return visibleTileWorkspace(source) != nil && visibleTileWorkspace(target) != nil
}

/// Snapshot only workspace placement. Never use a saved frame to move a window.
/// A newly revealed workspace or a screen change needs layout before activation.
@MainActor
struct VisibleTileDisplays {
    private let displays: [(Workspace, Rect)]

    init?() {
        guard case .empty = config.onFocusedMonitorChanged, !FocusMode.shared.isActive,
              workspaceFocusHold == nil, currentlyManipulatedWithMouseWindowId == nil, !isLeftMouseButtonDown else { return nil }
        displays = Workspace.all.compactMap { workspace in
            guard workspace.isVisible, let screen = workspace.nodeMonitorInfo else { return nil }
            return (workspace, screen.rect)
        }
        if displays.count < 2 { return nil }
    }

    func canHandOff(from source: Window?, to target: Window?) -> Bool {
        guard let source, let target, workspaceFocusHold == nil, !isLeftMouseButtonDown,
              let from = display(of: source), let to = display(of: target), from != to else { return false }
        let screens = globalUnsortedMonitorInfos
        return screens.contains { $0.rect == from } && screens.contains { $0.rect == to }
    }

    private func display(of window: Window) -> Rect? {
        guard let workspace = visibleTileWorkspace(window), let screen = workspace.nodeMonitorInfo,
              let frame = window.lastAppliedLayoutPhysicalRect, screen.rect.contains(frame.center),
              displays.contains(where: { $0.0 === workspace && $0.1 == screen.rect }) else { return nil }
        return screen.rect
    }
}

enum RunSessionGuard: Sendable {
    case forceRun
    case requiresEnabled

    @MainActor
    static var isServerEnabled: Self? { TrayMenuModel.shared.isEnabled ? requiresEnabled : nil }
    @MainActor
    static func isServerEnabled(orIsEnableCommand command: (any Command)?) -> Self? {
        command is EnableCommand ? .forceRun : .isServerEnabled
    }
}

@MainActor
func refreshModel_nonCancellable() async {
    if refreshSessionEvent?.isFocusFollowsMouse == true {
        await checkOnFocusChangedCallbacks_nonCancellable()
    } else {
        gcMonitors() // Assign pinned workspaces to the screens that are connected now
        Workspace.garbageCollectUnusedWorkspaces()
        Workspace.forceAssignWorkspaces()
        await checkOnFocusChangedCallbacks_nonCancellable()
        normalizeContainers()
        checkWindowWorkspaceChanges()
    }
}

@MainActor
private func refresh(background: Bool) async throws -> Set<pid_t> {
    // Garbage collect terminated apps and windows before working with all windows
    let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    let mapping: [MacApp: MacAppRefreshResult] = try await MacApp
        .refreshAllAndGetAliveWindowIds(frontmostAppBundleId: frontmost, background: background)
    var timedOut: Set<pid_t> = []
    for (app, result) in mapping where result.shouldRetry {
        if background && result.timedOut { timedOut.insert(app.pid) }
        scheduleEnumerationRetry(.app(app.pid))
    }

    let missing = MacWindow.allWindows.filter { mapping[$0.macApp]?.windows[$0.windowId] == nil }
    if !missing.isEmpty {
        // The session can lock while the AX workers are enumerating.
        let locked = frontmost == lockScreenAppBundleId || NSWorkspace.shared.frontmostApplication?.bundleIdentifier == lockScreenAppBundleId
        cacheClosedWindowIfNeeded(disappearing: missing, screenLocked: locked)
        for window in missing {
            window.garbageCollect(skipClosedWindowsCache: true)
        }
    }
    for (app, result) in mapping {
        app.reconcileKnownWindows(result)
        for (windowId, lifeStatus) in result.windows {
            // A focused native tab may arrive before AXWindows; invisible unknown IDs are only
            // placeholders until a complete enumeration can match them to their logical window.
            if MacWindow.allWindowsMap[windowId] == nil && !shouldRegisterFocusedWindow(lifeStatus: lifeStatus, incomplete: result.incomplete) { continue }
            try await MacWindow.getOrRegister(windowId: windowId, macApp: app)?.lifeStatus = lifeStatus
        }
    }

    // Garbage collect workspaces after apps, because workspaces contain apps.
    Workspace.garbageCollectUnusedWorkspaces()
    return timedOut
}

func refreshObs(_: AXObserver, _: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    Task.startUnstructured { @MainActor in
        if !TrayMenuModel.shared.isEnabled { return }
        if notif == kAXUIElementDestroyedNotification || notif == kAXFocusedWindowChangedNotification ||
            notif == kAXMainWindowChangedNotification || notif == kAXWindowMiniaturizedNotification
        {
            FocusOverlays.shared.windowMayHaveClosed()
        }
        scheduleCancellableCompleteRefreshSession(.ax(notif))
    }
}

@MainActor
private func layoutWorkspaces() async throws {
    if !TrayMenuModel.shared.isEnabled {
        FocusMode.shared.stop()
        for workspace in Workspace.all {
            WorkspaceParking.reveal(workspace)
            try await workspace.layoutWorkspace() // Unhide tiling windows from corner
        }
        FocusOverlays.shared.hide()
        WorkspaceParking.removeCovers()
        return
    }
    await FocusMode.shared.syncWithFocus()
    let monitors = globalUnsortedMonitorInfos
    let parking = WorkspaceParking(monitors: monitors)
    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    for monitor in monitors {
        let workspace = monitor.visibleWorkspace
        WorkspaceParking.reveal(workspace)
        try await workspace.layoutWorkspace()
    }
    try await parking.hideInactiveWorkspaces()
    FocusOverlays.shared.refreshAfterLayout()
}

@MainActor
private func normalizeContainers() {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        workspace.normalizeContainers()
    }
}
