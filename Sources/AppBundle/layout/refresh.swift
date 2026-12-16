import AppKit
import Common

@MainActor
let desktopSessions = DesktopSessionCoordinator()
@MainActor var activeRefreshTask: Task<Void, Never>? { desktopSessions.active }

@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
    request: DesktopSessionCoordinator.Request = .event,
) {
    desktopSessions.schedule(request) {
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces,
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
    optimisticallyPreLayoutWorkspaces: Bool = false,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !TrayMenuModel.shared.isEnabled { return }
    refreshRetries.sessionStarted()
    let res = await Result {
        try await $refreshSessionEvent.withValue(event) {
            try await syncFocusFromMacOs(.cancellable)

            if shouldLayoutWorkspaces && optimisticallyPreLayoutWorkspaces { try await layoutWorkspaces() }

            await refreshModel_nonCancellable()
            try await refresh()
            gcMonitors()

            updateTrayText()
            SecureInputPanel.shared.refresh()
            try await normalizeLayoutReason()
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
/// A lone focus command needs no intermediate shell refresh or cache reset.
@MainActor
func performHotkey(_ commands: Shell<any Command>) async throws {
    guard TrayMenuModel.shared.isEnabled else { throw CancellationError() }
    if case .cmd(let command as FocusCommand) = commands, case .direction = command.args.target,
       case .empty = config.onFocusChanged
    {
        try await performLightSession(.hotkeyBinding, directionalFocus: true) {
            _ = await command.run(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut)
        }
    } else {
        try await performLightSession(.hotkeyBinding) {
            _ = await commands.run(.defaultEnv, .emptyStdin)
        }
    }
}

@MainActor
private func performLightSession<T>(
    _ event: RefreshSessionEvent,
    directionalFocus: Bool = false,
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    return try await $refreshSessionEvent.withValue(event) {
        try await syncFocusFromMacOs(.cancellable)
        let focusBefore = globalFocus.windowOrNil

        await refreshModel_nonCancellable()
        let result = try await body()
        await refreshModel_nonCancellable()

        let focusAfter = globalFocus.windowOrNil

        // setFocus already moved the border. For two visible tiles, give macOS
        // the window now and leave unrelated geometry to the scheduled refresh.
        let immediate = directionalFocus && canFocusBeforeLayout(from: focusBefore, to: focusAfter)
        if immediate { focusAfter?.nativeFocus() }
        updateTrayText()
        SecureInputPanel.shared.refresh()
        if !event.isFocusFollowsMouse && !immediate { try await layoutWorkspaces() }
        if !immediate && focusBefore != focusAfter {
            focusAfter?.nativeFocus() // syncFocusToMacOs
        }
        if !event.isFocusFollowsMouse { scheduleCancellableCompleteRefreshSession(event) }
        return result
    }
}

/// Limit the shortcut to siblings in a plain tiled workspace. Accordion,
/// fullscreen and mouse manipulation may change geometry.
@MainActor
func canFocusBeforeLayout(from source: Window?, to target: Window?) -> Bool {
    guard let source, let target, source !== target,
          let root = source.parent as? TilingContainer, root === target.parent, root.layout == .tiles,
          let workspace = root.parent as? Workspace, workspace.isVisible,
          !FocusMode.shared.isActive, currentlyManipulatedWithMouseWindowId == nil else { return false }
    func isVisibleTile(_ window: Window) -> Bool {
        guard window.lifeStatus == .alive, window.layoutReason == .standard, !window.isFullscreen,
              !window.isAwaitingOnWindowDetected, !window.isHiddenInCorner else { return false }
        return window.lastAppliedLayoutPhysicalRect != nil
    }
    return isVisibleTile(source) && isVisibleTile(target)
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
    @MainActor
    static func checkServerIsEnabledOrDie(fileId: MyFileId = #myFileId) -> Self {
        .isServerEnabled ?? dieT("server is disabled", fileId: fileId)
    }
}

@MainActor
func refreshModel_nonCancellable() async {
    if refreshSessionEvent?.isFocusFollowsMouse == true {
        await checkOnFocusChangedCallbacks_nonCancellable()
    } else {
        Workspace.garbageCollectUnusedWorkspaces()
        Workspace.forceAssignWorkspaces()
        await checkOnFocusChangedCallbacks_nonCancellable()
        normalizeContainers()
        checkWindowWorkspaceChanges()
    }
}

@MainActor
private func refresh() async throws {
    // Garbage collect terminated apps and windows before working with all windows
    let frontmost = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
    let mapping: [MacApp: MacAppRefreshResult] = try await MacApp
        .refreshAllAndGetAliveWindowIds(frontmostAppBundleId: frontmost)
    for (app, result) in mapping where result.shouldRetry {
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
