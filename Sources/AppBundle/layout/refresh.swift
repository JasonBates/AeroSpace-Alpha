import AppKit
import Common

@MainActor
private(set) var activeRefreshTask: Task<(), any Error>? = nil

@MainActor
private var enumerationRetryTask: Task<(), Never>? = nil
@MainActor
private var enumerationRetryDue: ContinuousClock.Instant? = nil
@MainActor
private var enumerationRetryBackoff = RefreshRetryBackoff()
/// Unit tests don't start retries: one would run a refresh session against the real desktop in a later test
@MainActor
var enumerationRetryRequestsForTests: [RefreshRetryCause] = []

/// Delay before retrying a refresh after an app failed to answer the window enumeration in time:
/// exponential backoff capped at 30 seconds, so a permanently hung app can't cause a refresh storm
func enumerationRetryDelaySeconds(attempt: Int) -> Int {
    min(1 << min(attempt, 5), 30)
}

/// What a retried refresh waits for. Each cause backs off on its own
enum RefreshRetryCause: Hashable {
    /// The app's window list is incomplete
    case app(pid_t)
    /// A decision about a known window waits on an AX read
    case window(OpaqueWindowId)
    /// A window the app enumerated, not tracked yet: its native tab fingerprint couldn't be read
    case nativeWindow(pid_t, UInt32)
}

/// Backoff per cause, so that one window or app that keeps timing out backs off to 30 seconds without making a
/// new, transient timeout elsewhere wait that long too. A cause no longer seen during a complete refresh
/// session is resolved, and starts from the short delay again next time
struct RefreshRetryBackoff {
    private var attempts: [RefreshRetryCause: Int] = [:]
    private var seenSinceLastSession: Set<RefreshRetryCause> = []

    /// The delay before the retry for this cause. One attempt per session, however often the cause is seen in it
    mutating func nextDelaySeconds(for cause: RefreshRetryCause) -> Int {
        if seenSinceLastSession.insert(cause).inserted { attempts[cause, default: 0] += 1 }
        return enumerationRetryDelaySeconds(attempt: attempts[cause, default: 1] - 1)
    }

    mutating func refreshSessionCompleted() {
        attempts = attempts.filter { seenSinceLastSession.contains($0.key) }
        seenSinceLastSession = []
    }
}

/// Schedule a delayed complete refresh because some app didn't respond in time to the window enumeration
/// request, or to another AX read that a decision about a window waits on (AX timeout series, upstream 2a0035f5).
/// One pending retry, due at the earliest time any cause asks for. Upstream PR #2326, issue #1615
@MainActor
func scheduleEnumerationRetry(_ cause: RefreshRetryCause) {
    if isUnitTest {
        enumerationRetryRequestsForTests.append(cause)
        return
    }
    let due = ContinuousClock.now + .seconds(enumerationRetryBackoff.nextDelaySeconds(for: cause))
    if let enumerationRetryDue, enumerationRetryDue <= due { return }
    enumerationRetryTask?.cancel()
    enumerationRetryDue = due
    enumerationRetryTask = Task.startUnstructured { @MainActor in
        try? await Task.sleep(until: due, clock: .continuous)
        if Task.isCancelled { return } // Replaced by an earlier retry, which owns the state now
        enumerationRetryTask = nil
        enumerationRetryDue = nil
        scheduleCancellableCompleteRefreshSession(.ax("windowsEnumerationRetry"))
    }
}

@MainActor
func scheduleCancellableCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) {
    activeRefreshTask?.cancel()
    activeRefreshTask = Task.startUnstructured { @MainActor in
        try checkCancellation()
        await runHeavyCompleteRefreshSession(
            event,
            assumeCancellable: true,
            optimisticallyPreLayoutWorkspaces: optimisticallyPreLayoutWorkspaces,
        )
    }
}

@MainActor
func runHeavyCompleteRefreshSession(
    _ event: RefreshSessionEvent,
    assumeCancellable: Bool,
    layoutWorkspaces shouldLayoutWorkspaces: Bool = true,
    optimisticallyPreLayoutWorkspaces: Bool = false,
) async {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    if !TrayMenuModel.shared.isEnabled { return }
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
            enumerationRetryBackoff.refreshSessionCompleted()
            savePersistedLayoutIfChanged()
        case .failure(let err as CancellationError): check(assumeCancellable, "Non cancellable refresh session was canceled: \(err) (\(type(of: err)))")
        case .failure(let err): die("Illegal error: \(err)")
    }
}

@MainActor
func runLightSession<T>(
    _ event: RefreshSessionEvent,
    _: RunSessionGuard,
    body: @MainActor () async throws -> T,
) async throws -> T {
    let state = signposter.beginInterval(#function, "event: \(event) axTaskLocalAppThreadToken: \(axTaskLocalAppThreadToken?.idForDebug)")
    defer { signposter.endInterval(#function, state) }
    activeRefreshTask?.cancel() // Give priority to runSession
    activeRefreshTask = nil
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

    @MainActor
    static var isServerEnabled: Self? { TrayMenuModel.shared.isEnabled ? forceRun : nil }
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
    let mapping = try await MacApp
        .refreshAllAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
    for (app, result) in mapping where result.incomplete {
        scheduleEnumerationRetry(.app(app.pid))
    }

    for window in MacWindow.allWindows where mapping[window.macApp]?.windows[window.windowId] == nil {
        window.garbageCollect(skipClosedWindowsCache: false)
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
    var monitorToHideSpot: [CGPoint: (corner: OptimalHideCorner, monitor: MonitorInfo)] = [:]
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
        let spot = monitorToHideSpot[workspace.workspaceMonitorInfo.rect.topLeftCorner]
        let windows = workspace.allInhabitedLeafWindowsRecursive
        for window in windows {
            try await (window as! MacWindow).hideInCorner(spot?.corner ?? .bottomRightCorner, on: spot?.monitor) // todo as!
        }
        if config.hiddenWindowsOcclusionCover && !windows.isEmpty {
            let corner = spot?.corner ?? .bottomRightCorner
            let monitor = spot?.monitor ?? workspace.workspaceMonitorInfo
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
