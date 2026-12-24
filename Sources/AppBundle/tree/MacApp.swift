import AppKit
import Common

// Potential alternative implementation
// https://github.com/swiftlang/swift-evolution/blob/main/proposals/0392-custom-actor-executors.md
// (only available since #macos14)
final class MacApp: AbstractApp {
    /*conforms*/ let pid: Int32
    /*conforms*/ let rawAppBundleId: String?
    let appId: KnownBundleId?
    let nsApp: NSRunningApplication
    /// Retain this incarnation after exit, when kernel lookup can no longer recover it.
    private let launchProcessIdentity: LaunchProcessIdentity?
    private let axApp: ThreadGuardedValue<AXUIElement>
    private let appAxSubscriptions: ThreadGuardedValue<[AxSubscription]> // keep subscriptions in memory
    private let windows: ThreadGuardedValue<[UInt32: AxWindow]> = .init([:])
    private let windowIdentity = NativeWindowIdentity()
    private(set) var windowsCount = 0
    var lastFocusedNativeWindowOpaqueId: OpaqueWindowId? = nil
    @MainActor private(set) var launchPlacementSnapshot: MacAppRefreshResult?
    private var thread: Thread?
    private var setFrameJobs: [OpaqueWindowId: RunLoopJob] = [:]
    /*conforms*/ var name: String? { nsApp.localizedName }
    /*conforms*/ var execPath: String? { nsApp.executableURL?.path }
    /*conforms*/ var bundlePath: String? { nsApp.bundleURL?.path }

    // todo think if it's possible to integrate this global mutable state to https://github.com/nikitabobko/AeroSpace/issues/1215
    //      and make deinitialization automatic in deinit
    @MainActor static var allAppsMap: [pid_t: MacApp] = [:]
    @MainActor private static var wipPids: [pid_t: AwaitableOneTimeBroadcastLatch] = [:]

    private init(
        _ nsApp: NSRunningApplication,
        _ pid: pid_t,
        _ axApp: AXUIElement,
        _ axSubscriptions: [AxSubscription],
        _ thread: Thread,
    ) {
        self.nsApp = nsApp
        self.launchProcessIdentity = launchWindowProcessIdentity(nsApp)
        self.axApp = .init(axApp)
        self.pid = pid
        self.rawAppBundleId = nsApp.bundleIdentifier
        self.appId = nsApp.bundleIdentifier.flatMap { KnownBundleId.init(rawValue: $0) }
        assert(!axSubscriptions.isEmpty)
        self.appAxSubscriptions = .init(axSubscriptions)
        self.thread = thread
    }

    @MainActor @discardableResult static func getOrRegister(_ nsApp: NSRunningApplication) async throws -> MacApp? {
        // Don't perceive any of the lock screen windows as real windows
        // Otherwise, false positive ax notifications might trigger that lead to gcWindows
        if nsApp.bundleIdentifier == lockScreenAppBundleId { return nil }
        guard let pid = resolveRealPid(nsApp) else { return nil }
        // AX requests crash if you send them to yourself
        if pid == myPid { return nil }

        if let existing = allAppsMap[pid] { return existing }
        try checkCancellation(.cancellable)
        if let wip = wipPids[pid] {
            try await wip.await(.cancellable)
            return allAppsMap[pid]
        }
        let wip = AwaitableOneTimeBroadcastLatch()
        wipPids[pid] = wip

        let thread = Thread {
            $axTaskLocalAppThreadToken.withValue(AxAppThreadToken(pid: pid, idForDebug: nsApp.idForDebug)) {
                let axApp = AXUIElementCreateApplication(pid)
                let handlers: HandlerToNotifKeyMapping = unsafe [
                    (refreshObs, [kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification] + (experimentalNativeTabs ? [kAXMainWindowChangedNotification] : [])),
                ]
                let job = RunLoopJob(.cancellable)
                let subscriptions = (try? unsafe AxSubscription.bulkSubscribe(pid, axApp, job, handlers)) ?? []
                let isGood = !subscriptions.isEmpty
                let app = isGood ? MacApp(nsApp, pid, axApp, subscriptions, Thread.current) : nil

                let appAxSubscriptionsThreadGuarded = app?.appAxSubscriptions
                let windowsThreadGuarded = app?.windows
                let axAppThreadGuarded = app?.axApp

                Task.startUnstructured { @MainActor in
                    allAppsMap[pid] = app
                    wipPids[pid] = nil
                    await wip.signalToAll()
                }
                if isGood {
                    CFRunLoopRun()

                    // Destroy AX objects in reverse order of their creation
                    appAxSubscriptionsThreadGuarded?.destroy()
                    windowsThreadGuarded?.destroy()
                    axAppThreadGuarded?.destroy()
                }
            }
        }
        thread.name = "AxAppThread \(nsApp.idForDebug)"
        thread.start()

        try await wip.await(.cancellable)
        return allAppsMap[pid]
    }

    /// NSRunningApplication.isTerminated is not enough on its own: it stayed false for a Discord process that had
    /// exited after the app replaced its own bundle with a launcher build while running, which left the app in
    /// allAppsMap (and in list-apps) for good. The process id is the real one (see resolveRealPid), so ask the kernel too
    var isGone: Bool { nsApp.isTerminated || isProcessGone(pid) }

    func nativeWindowId(of windowId: OpaqueWindowId) -> UInt32? { windowIdentity.nativeId(of: windowId) }

    func opaqueWindowId(of nativeWindowId: UInt32) -> OpaqueWindowId? { windowIdentity.logicalId(of: nativeWindowId) }

    // todo merge together with detectNewWindows
    func getFocusedWindow(_ cm: CancellationMode) async throws -> ResOrTimeout<Window?> {
        let focused = try await thread?.runInLoop(cm) { [pid, axApp, windows] job -> ResOrTimeout<UInt32?> in
            let read = axApp.threadGuarded.getIndividual(Ax.focusedWindowReportingTimeoutsAttr)
            return switch read.flatMap({ $0 ?? .res(nil) }) {
                case .res(let focused?):
                    try windows.threadGuarded.getOrRegisterAxWindow(windowId: focused.windowId, focused.ax, pid, job).map { $0?.windowId }
                case .res(nil): .res(nil)
                case .timeout: .timeout
            }
        }
        let nativeWindowId: UInt32
        switch focused {
            case .res(let id?): nativeWindowId = id
            case .res(nil), nil:
                windowIdentity.recordFocus(nil)
                return .res(nil)
            case .timeout: return .timeout
        }
        windowIdentity.recordFocus(nativeWindowId)
        // Resolve tab swaps before registering the focused native ID. Otherwise a new tab would
        // emit window-detected and run callbacks before refresh discovers its existing logical window.
        let result = try await refreshAndGetAliveWindowIds(frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier)
        reconcileKnownWindows(result)
        if result.shouldRetry { scheduleEnumerationRetry(.app(pid)) }
        guard let windowId = opaqueWindowId(of: nativeWindowId) else { return .res(nil) }
        // AXFocusedWindow can report a new tab one refresh before AXWindows. Delay its first
        // registration until it is enumerated, so the next complete refresh can remap it atomically.
        guard shouldRegisterFocusedWindow(lifeStatus: result.windows[windowId], incomplete: result.incomplete) else {
            return .res(MacWindow.allWindowsMap[windowId])
        }
        // getOrRegister returns nil only when it defers the registration to a later refresh
        guard let window = try await MacWindow.getOrRegister(windowId: windowId, macApp: self) else { return .timeout }
        return .res(window)
    }

    /// nil if the count is unknown: the app didn't answer, or one of its windows didn't. Ax.windowsAttr drops
    /// an element whose window id can't be read, so a busy two-window app could be counted as having one
    func getAxWindowsCount(_ cm: CancellationMode) async throws -> Int? {
        try await thread?.runInLoop(cm) { [axApp] job in
            axWindowsCount(axApp.threadGuarded.getIndividual(Ax.windowsReportingTimeoutsAttr))
        }
    }

    // The AX worker can already have dropped the window while the main model still knows about it.
    // Always complete the wait, even for a missing window, and bound it if the worker has stopped.
    func withWindowForTermination<T: Sendable>(
        _ windowId: OpaqueWindowId,
        until deadline: DispatchTime,
        _ body: @Sendable @escaping (AXUIElement, AXUIElement, RunLoopJob) throws -> T?,
    ) -> ResOrTimeout<T?> {
        guard let thread, let nativeId = windowIdentity.nativeId(of: windowId) else { return .res(nil) }
        guard DispatchTime.now() < deadline else { return .timeout }
        let expires = min(deadline, DispatchTime.now() + .milliseconds(500))
        let future = CompletableFuture<T?>()
        thread.runInLoopAsync(job: RunLoopJob(.nonCancellable)) { [windows, axApp] job in
            guard DispatchTime.now() < expires else { return }
            future.complete(try? windows.threadGuarded[nativeId].flatMap { try body($0.ax, axApp.threadGuarded, job) })
        }
        guard let result = future.blockingGet(until: expires) else { return .timeout }
        return .res(result)
    }

    func isWindowHeuristic(_ windowId: OpaqueWindowId, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        return try await withWindow(windowId, cm) { [nsApp, axApp, appId] window, job in
            window.isWindowHeuristic(axApp: axApp.threadGuarded, appId, nsApp.activationPolicy, windowLevel)
        } ?? .res(false)
    }

    func getAxUiElementWindowType(_ windowId: OpaqueWindowId, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<AxUiElementWindowType> {
        return try await withWindow(windowId, cm) { [nsApp, axApp, appId] window, job in
            window.getWindowType(axApp: axApp.threadGuarded, appId, nsApp.activationPolicy, windowLevel)
        } ?? .res(.window)
    }

    func isDialogHeuristic(_ windowId: OpaqueWindowId, _ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        try await withWindow(windowId, cm) { [appId] window, job in
            window.isDialogHeuristic(appId, windowLevel)
        } ?? .res(false)
    }

    func dumpWindowAxInfo(windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> [String: Json] {
        try await withWindow(windowId, cm) { window, job in
            dumpAxRecursive(window, .window)
        } ?? [:]
    }

    func dumpAppAxInfo(_ cm: CancellationMode) async throws -> [String: Json] {
        try await thread?.runInLoop(cm) { [axApp] job in
            dumpAxRecursive(axApp.threadGuarded, .app)
        } ?? [:]
    }

    func getAxTitle(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> String? {
        try await withWindow(windowId, cm) { window, job in
            window.get(Ax.titleAttr)
        }
    }

    @MainActor func getWindowLevel(_ windowId: OpaqueWindowId, _ cm: CancellationMode) async throws -> MacOsWindowLevel? {
        guard let nativeWindowId = windowIdentity.nativeId(of: windowId) else { return nil }
        return try await AppBundle::getWindowLevel(forNativeId: nativeWindowId, cm)
    }

    @MainActor static func refreshAllAndGetAliveWindowIds(
        frontmostAppBundleId: String?, background: Bool,
    ) async throws -> [MacApp: MacAppRefreshResult] {
        for app in MacApp.allAppsMap.values { // gc dead apps
            try checkCancellation(.cancellable)
            if app.isGone {
                await app.destroy()
            }
        }
        return try await withThrowingTaskGroup(
            of: (MainActorRef<MacApp>, MacAppRefreshResult).self,
            returning: [MacApp: MacAppRefreshResult].self,
        ) { group in
            @MainActor func refreshTheApp(_ app: MacApp) {
                group.addTask { @Sendable @MainActor in
                    let snapshot = try await app.refreshAndGetAliveWindowIds(frontmostAppBundleId: frontmostAppBundleId, background: background)
                    return (MainActorRef.init(app), snapshot)
                }
            }
            // Register new apps
            for nsApp in NSWorkspace.shared.runningApplications {
                try checkCancellation(.cancellable)
                if nsApp.activationPolicy == .regular, let app = try await MacApp.getOrRegister(nsApp) {
                    refreshTheApp(app)
                }
            }
            for app in MacApp.allAppsMap.values {
                try checkCancellation(.cancellable)
                // "About this Mac" window, TouchID, and a lot of other utility windows
                // We don't monitor them actively as we do for regular apps, but if a window of one of those utility
                // apps got focused it will end up in allAppsMap
                if app.nsApp.activationPolicy != .regular {
                    refreshTheApp(app)
                }
            }
            var result: [MacApp: MacAppRefreshResult] = [:]
            for try await (macAppRef, windowIds) in group {
                result[macAppRef.value] = windowIds
            }
            return result
        }
    }

    @MainActor private func refreshAndGetAliveWindowIds(
        frontmostAppBundleId: String?, requireCompleteEnumeration: Bool = false, background: Bool = false,
    ) async throws -> MacAppRefreshResult {
        if isGone {
            await destroy()
            if requireCompleteEnumeration { throw LaunchWindowBaselineError.unavailable }
            return .empty
        }
        guard let thread else {
            if requireCompleteEnumeration { throw LaunchWindowBaselineError.unavailable }
            return .empty
        }
        let locked = frontmostAppBundleId == lockScreenAppBundleId
        let prior = windowIdentity.beforeRead
        let read = WindowListJob<NativeWindowIdentity.Snapshot>(interruptible: background)
        let snapshot = try await read.run(on: thread) { [pid, windows, axApp] job in
            // A tab click can end while AXWindows is being read. Use the same decision for
            // every registration in this batch and for tab reconciliation on the main actor.
            let mouseDownAtStart = isLeftMouseButtonDown
            var tracked = prior.retainingWindows(windows.threadGuarded)
            let axWindowsResult: ResOrTimeout<[WindowIdAndAxUiElement]?> = requireCompleteEnumeration
                ? axApp.threadGuarded.getIndividual(Ax.launchBaselineWindowsAttr)
                : axApp.threadGuarded.getIndividual(Ax.windowsReportingTimeoutsAttr).flattened()
            let axWindows = axWindowsResult.valueOrNil()
            // The normal refresh tolerates unavailable AX attributes. A launch baseline must
            // distinguish a successful empty array from an unreadable/failed enumeration.
            if requireCompleteEnumeration && axWindows == nil {
                throw LaunchWindowBaselineError.unavailable
            }
            var unresponsive = if case .timeout = axWindowsResult { true } else { false }
            var windowServerWindowIds: Set<UInt32>?
            var isWindowServerQueried = false
            if !locked {
                tracked = try tracked.filter { entry in
                    try job.checkCancellation()
                    return isTrackedWindowAlive(
                        isAppUnresponsive: &unresponsive,
                        containingWindowId: { entry.value.ax.containingNativeWindowId() },
                        windowStillExists: {
                            if !isWindowServerQueried {
                                windowServerWindowIds = getWindowServerWindowIds(ownerPid: pid)
                                isWindowServerQueried = true
                            }
                            return windowServerWindowIds?.contains(entry.key)
                        },
                    )
                }
            }
            try read.beginChanges()
            let liveWindowIds = axWindows.map { Set($0.map(\.windowId)) }
            let mouseDownDuringRead = mouseDownAtStart || isLeftMouseButtonDown
            var fingerprintPending: Set<UInt32> = []
            if !unresponsive {
                fingerprintPending = try registerEnumeratedWindows(axWindows ?? []) { id, window in
                    try job.checkCancellation()
                    return try tracked.getOrRegisterAxWindow(windowId: id, window, pid, job, mouseDown: mouseDownDuringRead).map { _ in () }
                }
            }
            if requireCompleteEnumeration && !launchWindowEnumerationIsComplete(
                attributeSucceeded: axWindows != nil,
                enumerated: liveWindowIds,
                tracked: Set(tracked.keys),
            ) {
                throw LaunchWindowBaselineError.unavailable
            }
            windows.threadGuarded = tracked
            let observation = WindowListRead.observe(
                tracked: tracked.keys,
                enumerated: liveWindowIds,
                previous: prior.statuses,
                unresponsive: unresponsive,
                locked: locked,
            )
            return NativeWindowIdentity.Snapshot(
                statuses: observation.statuses,
                read: observation.read,
                fingerprints: tracked.mapValues(\.fingerprint),
                fingerprintPending: fingerprintPending,
                mouseDownDuringRead: mouseDownDuringRead,
                enumerated: observation.read == .complete ? liveWindowIds : nil,
            )
        }
        windowsCount = snapshot.statuses.count
        for id in snapshot.fingerprintPending { scheduleEnumerationRetry(.nativeWindow(pid, id)) }
        let mouseDown = isLeftMouseButtonDown
        let allowPlacement = experimentalNativeTabs && !locked && !requireCompleteEnumeration &&
            launchPlacement.candidateToken(bundleId: rawAppBundleId ?? "") == nil
        let recentClick = allowPlacement && tabPress?.isRecent(in: pid) == true
        if placementPress != tabPress?.id || !allowPlacement {
            placementPress = tabPress?.id
            nativeIdsToPlaceWhereShown.removeAll()
            windowsChangedByPress.forgetDrag()
        }
        let snapshotResult = windowIdentity.reconcile(
            snapshot, after: prior,
            nativeTabs: experimentalNativeTabs, mouseDown: mouseDown, locked: locked, recentClick: recentClick,
            pendingWrites: setFrameJobs.keys, cancelFrameWrite: cancelFrameWrite,
        )
        launchPlacementSnapshot = snapshotResult
        if !allowPlacement {
            windowsChangedByPress = WindowsChangedByPress()
        } else if let enumerated = snapshot.enumerated, snapshot.fingerprintPending.isEmpty, !snapshotResult.incomplete {
            try await placeWindowsChangedByPress(enumerated, mouseDown: snapshot.mouseDownDuringRead || mouseDown, recentClick: recentClick)
        }
        return snapshotResult
    }

    private var windowsChangedByPress = WindowsChangedByPress()
    /// Windows a press made macOS show, show again or create (see WindowsChangedByPress), until handled
    private var placementPress: ContinuousClock.Instant?
    private var nativeIdsToPlaceWhereShown: [UInt32: TabPlacement] = [:]

    /// A new window that a press created, e.g. a tab dragged out of its window, goes where macOS shows it
    @MainActor func placementForTab(_ windowId: OpaqueWindowId) -> TabPlacement? {
        guard placementPress == tabPress?.id, tabPress?.isRecent(in: pid) == true,
              let id = nativeWindowId(of: windowId) else { return nil }
        return nativeIdsToPlaceWhereShown[id]
    }

    // Registration, launch placement and window rules take precedence over later rechecks.
    @MainActor func finishTabPlacement(_ nativeId: UInt32) {
        nativeIdsToPlaceWhereShown.removeValue(forKey: nativeId)
    }

    /// Dragging a tab out of a window or into another one makes macOS move windows itself, possibly to another
    /// monitor. Put them where macOS shows them, or the next layout pulls them back. Runs after the native tab
    /// reconciliation, which may have given a shown tab the logical window of the tab it replaced
    @MainActor private func placeWindowsChangedByPress(_ enumerated: Set<UInt32>, mouseDown: Bool, recentClick: Bool) async throws {
        if !mouseDown, recentClick, let id = windowsChangedByPress.possibleBackgroundDrop(enumerated),
           let display = tabPress?.dropDisplay
        {
            // A window that opened by itself during the drag must be on the display the drag ended on. A tab Alpha
            // already tracks can only have left its group, and the app may put it elsewhere than under the pointer.
            let isTracked = opaqueWindowId(of: id).flatMap { MacWindow.allWindowsMap[$0] } != nil
            nativeIdsToPlaceWhereShown[id] = isTracked ? .shown : .dropped(display)
        }
        let changed = windowsChangedByPress.observe(
            enumerated: enumerated,
            isMouseButtonDown: mouseDown,
            hadRecentClick: recentClick,
        )
        // Kept until handled: the burst of events after a release cancels refreshes, and a new window (a torn-off
        // tab) is often registered by a later refresh than the one that saw it appear
        if mouseDown { return }
        guard recentClick else {
            nativeIdsToPlaceWhereShown.removeAll()
            return
        }
        for id in changed { nativeIdsToPlaceWhereShown[id] = .shown }
        nativeIdsToPlaceWhereShown = nativeIdsToPlaceWhereShown.filter { enumerated.contains($0.key) }
        for (nativeId, placement) in nativeIdsToPlaceWhereShown {
            guard placementPress == tabPress?.id, tabPress?.isRecent(in: pid) == true else { return }
            // InitialWindowRegistration consumes the placement for a new window.
            guard let windowId = opaqueWindowId(of: nativeId), let window = MacWindow.allWindowsMap[windowId] else { continue }
            try await window.bindToMonitorWhereShown(placement)
            checkTileAfterTabDrop(windowId)
            nativeIdsToPlaceWhereShown.removeValue(forKey: nativeId)
        }
    }

    /// Reuse the upstream enumeration and native-tab reconciliation; never infer logical IDs here.
    @MainActor static func launchWindowBaseline(bundleId: String) async throws -> LaunchWindowBaseline {
        let processes = try launchWindowRunningProcesses(bundleId)
        guard processes.count <= 1 else { throw LaunchWindowBaselineError.unavailable }
        guard let identity = processes.first else { return LaunchWindowBaseline(process: nil, windowIds: []) }
        guard let nsApp = NSRunningApplication(processIdentifier: identity.pid),
              let app = try await getOrRegister(nsApp), app.launchProcessIdentity == identity,
              launchWindowProcessIdentity(app.nsApp) == identity
        else {
            throw LaunchWindowBaselineError.unavailable
        }
        let snapshot = try await app.refreshAndGetAliveWindowIds(
            frontmostAppBundleId: NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
            requireCompleteEnumeration: true,
        )
        guard !snapshot.incomplete, !nsApp.isTerminated,
              try launchWindowRunningProcesses(bundleId) == [identity] else { throw LaunchWindowBaselineError.unavailable }
        app.reconcileKnownWindows(snapshot)
        let managedIds = MacWindow.allWindows.filter { $0.macApp === app }.map(\.windowId)
        return LaunchWindowBaseline(process: identity, windowIds: Set(snapshot.windows.keys).union(managedIds))
    }

    @MainActor func reconcileKnownWindows(_ result: MacAppRefreshResult) {
        for window in MacWindow.allWindows where window.macApp === self {
            if let status = result.windows[window.windowId] {
                window.lifeStatus = status
            } else {
                // Capture focus/hold before marking it dead: resolved focus skips tombstones.
                window.garbageCollect(skipClosedWindowsCache: false)
            }
        }
        result.reconcileFocus(for: self)
    }

    private func destroy() async {
        let identity = launchProcessIdentity
        _ = await Task.startUnstructured { @MainActor [pid, identity] in
            if let identity { launchPlacement.processTerminated(identity) }
            _ = MacApp.allAppsMap.removeValue(forKey: pid)
        }.result
        for (_, job) in setFrameJobs {
            job.cancel()
        }
        setFrameJobs = [:]
        thread?.runInLoopAsync(job: RunLoopJob(.nonCancellable)) { job in CFRunLoopStop(CFRunLoopGetCurrent()) }
        thread = nil // Disallow all future job submissions
    }

    func withWindow<T>(
        _ windowId: OpaqueWindowId,
        _ cm: CancellationMode,
        _ body: @Sendable @escaping (AXUIElement, RunLoopJob) throws -> T?,
    ) async throws -> T? {
        guard let nativeWindowId = windowIdentity.nativeId(of: windowId) else { return nil }
        return try await thread?.runInLoop(cm) { [windows] job in
            guard let window = windows.threadGuarded[nativeWindowId] else { return nil }
            return try body(window.ax, job)
        }
    }


    enum WriteChannel {
        case frameOrState, focus, close
    }

    func cancelFrameWrite(_ windowId: OpaqueWindowId) {
        setFrameJobs.removeValue(forKey: windowId)?.cancel()
    }

    /// Resolve the logical ID before crossing to the app thread. Frame and state writes
    /// supersede a previous frame, whereas focus has its own process-wide cancellation slot.
    @discardableResult
    func submitWindowWrite(
        _ windowId: OpaqueWindowId, _ channel: WriteChannel, trace: WindowTrace.Receipt?,
        onMissing: (@Sendable () -> Void)? = nil,
        _ body: @Sendable @escaping (AXUIElement, AXUIElement, RunLoopJob) throws -> WindowOperationOutcome,
    ) -> RunLoopJob {
        if channel != .focus { cancelFrameWrite(windowId) }
        guard let nativeWindowId = windowIdentity.nativeId(of: windowId), let thread else {
            trace?.finish(.missing)
            onMissing?()
            return .cancelled
        }
        let job = thread.runInLoopAsync(job: RunLoopJob(.cancellable), autoCheckCancelled: trace == nil) { [windows, axApp] job in
            if job.isCancelled {
                trace?.finish(.cancelled)
                return
            }
            guard let window = windows.threadGuarded[nativeWindowId] else {
                trace?.finish(.missing)
                onMissing?()
                return
            }
            do {
                let result = try body(window.ax, axApp.threadGuarded, job)
                if channel == .close, result == .accepted {
                    windows.threadGuarded.removeValue(forKey: nativeWindowId)
                }
                // A frame with an observed size already completed its receipt on the worker.
                trace?.finish(result)
            } catch {
                trace?.finish(.cancelled)
            }
        }
        if channel == .frameOrState { setFrameJobs[windowId] = job }
        return job
    }
}

/// What the windows of one native tab group have in common. Captured when the window is first registered.
// periphery:ignore - Equatable
struct AxNativeTabGroupFingerprint: Equatable, Sendable {
    var axSubrole: String
    var hasCloseButton: Bool
    var hasFullscreenButton: Bool
    var hasMinimizeButton: Bool
}

/// The fingerprint is read once, when the window is first tracked, and kept for good. A read that timed out would
/// leave a bogus one (no subrole, no buttons) that matches the wrong window in a native tab swap or misses the
/// right one, so the window is tracked on a later refresh instead. Upstream ee90359d
func axNativeTabGroupFingerprint(of ax: AxUiElementMock) -> ResOrTimeout<AxNativeTabGroupFingerprint> {
    let (role, close, fullscreen, minimize) = ax.getMultiple(
        Ax.subroleAttr, Ax.closeButtonAttr, Ax.fullscreenButtonAttr, Ax.minimizeButtonAttr,
        stopOnError: false,
    )
    guard case .res(let subrole) = role,
          case .res(let closeButton) = close,
          case .res(let fullscreenButton) = fullscreen,
          case .res(let minimizeButton) = minimize
    else { return .timeout }
    return .res(AxNativeTabGroupFingerprint(
        axSubrole: subrole ?? "",
        hasCloseButton: closeButton != nil,
        hasFullscreenButton: fullscreenButton != nil,
        hasMinimizeButton: minimizeButton != nil,
    ))
}

private final class AxWindow {
    let windowId: UInt32
    let ax: AXUIElement
    let fingerprint: AxNativeTabGroupFingerprint
    // periphery:ignore
    private let axSubscriptions: [AxSubscription] // keep subscriptions in memory

    private init(windowId: UInt32, _ ax: AXUIElement, _ fingerprint: AxNativeTabGroupFingerprint, _ axSubscriptions: [AxSubscription]) {
        self.windowId = windowId
        self.ax = ax
        self.fingerprint = fingerprint
        assert(!axSubscriptions.isEmpty)
        self.axSubscriptions = axSubscriptions
    }

    /// `.timeout` if the fingerprint couldn't be read in time; `.res(nil)` if the window can't be subscribed to
    static func new(windowId: UInt32, _ ax: AXUIElement, _ pid: pid_t, _ job: RunLoopJob) throws -> ResOrTimeout<AxWindow?> {
        // Before subscribing, so that a timeout doesn't create subscriptions only to drop them
        guard case .res(let fingerprint) = axNativeTabGroupFingerprint(of: ax) else { return .timeout }
        let handlers: HandlerToNotifKeyMapping = unsafe [
            (refreshObs, [kAXUIElementDestroyedNotification, kAXWindowDeminiaturizedNotification, kAXWindowMiniaturizedNotification]),
            (movedObs, [kAXMovedNotification]),
            (resizedObs, [kAXResizedNotification]),
        ]
        let subscriptions = try unsafe AxSubscription.bulkSubscribe(pid, ax, job, handlers)
        if subscriptions.isEmpty { return .res(nil) }
        return .res(AxWindow(windowId: windowId, ax, fingerprint, subscriptions))
    }
}

extension [UInt32: AxWindow] {
    /// `.res(nil)` while the mouse is down or if the window can't be subscribed to. `.timeout` if the app didn't
    /// answer in time: unlike the other two, the refresh is then incomplete
    fileprivate mutating func getOrRegisterAxWindow(
        windowId id: UInt32,
        _ axWindow: AXUIElement,
        _ pid: pid_t,
        _ job: RunLoopJob,
        mouseDown: Bool = isLeftMouseButtonDown,
    ) throws -> ResOrTimeout<AxWindow?> {
        if let existing = self[id] { return .res(existing) }
        // Delay new window detection if mouse is down
        // It helps with apps that allow dragging their tabs out to create new windows
        // https://github.com/nikitabobko/AeroSpace/issues/1001
        if mouseDown { return .res(nil) }

        let window = try AxWindow.new(windowId: id, axWindow, pid, job)
        if case .res(let window?) = window { self[id] = window }
        return window
    }
}

/// nil if the WindowServer can't be asked: then nothing is known about the app's windows
private func getWindowServerWindowIds(ownerPid: pid_t) -> Set<UInt32>? {
    guard let infos = CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] else { return nil }
    return Set(infos.compactMap { info in
        guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ownerPid else { return nil }
        return (info[kCGWindowNumber as String] as? NSNumber)?.uint32Value
    })
}

// Some apps are started via a launcher process that exits after it starts the real process.
// E.g. Xcode 27 "Device Hub" (com.apple.dt.Devices) is started via DevicesTrampoline.
// For such apps, NSRunningApplication.processIdentifier is -1, and the real process isn't in
// NSWorkspace.runningApplications at all. Even NSRunningApplication(processIdentifier: realPid) returns
// an object with processIdentifier == -1. The workaround is to find the real pid by the owner pid of the windows
@MainActor
private func resolveRealPid(_ nsApp: NSRunningApplication) -> pid_t? {
    if nsApp.processIdentifier > 0 { return nsApp.processIdentifier }
    guard let bundleId = nsApp.bundleIdentifier else { return nil }
    // .optionAll because the windows of the app might be minimized or hidden
    guard let cfArray = CGWindowListCopyWindowInfo(.optionAll, CGWindowID(0)) as? [CFDictionary] else { return nil }
    var visitedPids: Set<pid_t> = []
    for elem in cfArray {
        let dict = elem as NSDictionary
        guard let _pid = dict[kCGWindowOwnerPID] else { continue }
        let pid = ((_pid as! CFNumber) as NSNumber).int32Value
        if pid <= 0 || !visitedPids.insert(pid).inserted { continue }
        if NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == bundleId {
            return pid
        }
    }
    return nil
}

/// True when no process has this id. A process owned by another user answers EPERM, which means it exists
func isProcessGone(_ pid: pid_t) -> Bool {
    pid > 0 && kill(pid, 0) == -1 && errno == ESRCH
}

final class MainActorRef<T>: Sendable {
    @MainActor var value: T
    @MainActor public init(_ value: T) { self.value = value }
}
