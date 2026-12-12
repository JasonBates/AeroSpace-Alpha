import AppKit
import Common

@MainActor
let desktopSessions = DesktopSessionCoordinator()
@MainActor var activeRefreshTask: Task<Void, Never>? { desktopSessions.active }

@MainActor
private var refreshRetry = RefreshRetryState()
@MainActor var refreshTotals: RefreshRetryState.Totals { refreshRetry.totals }

@MainActor
private var refreshRetryTimer: Task<(), Never>? = nil
/// Unit tests don't start retries: one would run a refresh session against the real desktop in a later test
@MainActor
var enumerationRetryRequestsForTests: [RefreshRetryCause] = []

/// Schedule a delayed complete refresh because some app didn't respond in time to the window enumeration
/// request, or to another AX read that a decision about a window waits on (AX timeout series, upstream 2a0035f5).
/// One pending retry, due at the earliest time any cause asks for. Upstream PR #2326, issue #1615
@MainActor
func scheduleEnumerationRetry(_ cause: RefreshRetryCause) {
    if isUnitTest {
        enumerationRetryRequestsForTests.append(cause)
        return
    }
    guard let due = refreshRetry.requested(cause, now: .now) else { return }
    refreshRetryTimer?.cancel()
    refreshRetryTimer = Task.startUnstructured { @MainActor in
        try? await Task.sleep(until: due, clock: .continuous)
        if Task.isCancelled { return } // Replaced by an earlier retry
        refreshRetryTimer = nil
        if refreshRetry.retryFired() { startEnumerationRetrySession() }
    }
}

@MainActor
private func startEnumerationRetrySession() {
    scheduleCancellableCompleteRefreshSession(.ax("windowsEnumerationRetry"), request: .retry)
}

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
    refreshRetry.sessionStarted()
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
    if refreshRetry.sessionEnded(completed: (try? res.get()) != nil), !isUnitTest { startEnumerationRetrySession() }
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

@MainActor
private func performLightSession<T>(
    _ event: RefreshSessionEvent,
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

        updateTrayText()
        SecureInputPanel.shared.refresh()
        if !event.isFocusFollowsMouse { try await layoutWorkspaces() }
        if focusBefore != focusAfter {
            focusAfter?.nativeFocus() // syncFocusToMacOs
        }
        if !event.isFocusFollowsMouse { scheduleCancellableCompleteRefreshSession(event) }
        return result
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
        scheduleCancellableCompleteRefreshSession(.ax(notif))
    }
}

@MainActor
private func layoutWorkspaces() async throws {
    if !TrayMenuModel.shared.isEnabled {
        FocusMode.shared.stop()
        for workspace in Workspace.all {
            workspace.allInhabitedLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
            try await workspace.layoutWorkspace() // Unhide tiling windows from corner
        }
        FocusedWindowBorder.shared.hide()
        HideCornerCovers.shared.hideAll()
        return
    }
    await FocusMode.shared.syncWithFocus()
    let monitors = globalUnsortedMonitorInfos
    let spots = hideSpots(monitors.map(\.rect))
    var monitorToHideSpot: [Point: (corner: OptimalHideCorner, monitor: MonitorInfo)] = [:]
    for (monitor, spot) in zip(monitors, spots) {
        monitorToHideSpot[monitor.rect.topLeftCorner] = (spot.corner, monitors[spot.monitorIndex])
    }

    // to reduce flicker, first unhide visible workspaces, then hide invisible ones
    for monitor in monitors {
        let workspace = monitor.visibleWorkspace
        workspace.allInhabitedLeafWindowsRecursive.forEach { ($0 as! MacWindow).unhideFromCorner() } // todo as!
        try await workspace.layoutWorkspace()
    }
    var coveredSpots: [HideCornerCoverSpot: Rect] = [:]
    for workspace in Workspace.all where !workspace.isVisible {
        guard let monitorInfo = workspace.nodeMonitorInfo else { continue }
        let spot = monitorToHideSpot[monitorInfo.rect.topLeftCorner]
        let windows = workspace.allInhabitedLeafWindowsRecursive
        for window in windows {
            guard !workspace.isVisible, workspace.nodeMonitorInfo != nil, window.nodeWorkspace === workspace else { continue }
            try await (window as! MacWindow).hideInCorner(spot?.corner ?? .bottomRightCorner, on: spot?.monitor) // todo as!
        }
        if workspace.nodeMonitorInfo != nil, !workspace.isVisible, config.hiddenWindowsOcclusionCover && !windows.isEmpty {
            let corner = spot?.corner ?? .bottomRightCorner
            let monitor = spot?.monitor ?? monitorInfo
            coveredSpots[HideCornerCoverSpot(monitorTopLeft: monitor.rect.topLeftCorner, corner: corner)] =
                hideCornerCoverRect(visibleRect: monitor.visibleRect, corner: corner)
        }
    }
    HideCornerCovers.shared.sync(coveredSpots)
    FocusMode.shared.refreshBackdrop()

    FocusedWindowBorder.shared.refresh()
}

@MainActor
private func normalizeContainers() {
    // Can't do it only for visible workspace because most of the commands support --window-id and --workspace flags
    for workspace in Workspace.all {
        workspace.normalizeContainers()
    }
}
