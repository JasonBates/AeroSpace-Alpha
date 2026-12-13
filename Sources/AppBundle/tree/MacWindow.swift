import AppKit
import Common

final class MacWindow: Window {
    let macApp: MacApp
    var platform: MacWindowOperations { MacWindowOperations(app: macApp, windowId: windowId) }
    private let parking = WindowCornerParking()

    @MainActor private init(
        _ id: OpaqueWindowId,
        _ actor: MacApp,
        lastFloatingSize: CGSize?,
        parent: NonLeafTreeNodeObject,
        adaptiveWeight: CGFloat,
        index: Int,
    ) {
        self.macApp = actor
        super.init(id: id, actor, lastFloatingSize: lastFloatingSize, parent: parent, adaptiveWeight: adaptiveWeight, index: index)
    }

    @MainActor static var allWindowsMap: [OpaqueWindowId: MacWindow] = [:]
    @MainActor static var allWindows: [MacWindow] { Array(allWindowsMap.values) }

    @MainActor
    @discardableResult
    static func getOrRegister(windowId: OpaqueWindowId, macApp: MacApp) async throws -> MacWindow? {
        if let existing = allWindowsMap[windowId] { return existing }
        guard let registration = try await InitialWindowRegistration(windowId: windowId, macApp: macApp) else {
            scheduleEnumerationRetry(.window(windowId))
            return allWindowsMap[windowId]
        }

        // Claim, workspace resolution and tree insertion must remain synchronous.
        try checkCancellation(.cancellable)
        if let existing = allWindowsMap[windowId] { return existing }
        guard let data = registration.claimBinding() else {
            scheduleEnumerationRetry(.window(windowId))
            return nil
        }
        let window = MacWindow(windowId, macApp, lastFloatingSize: registration.floatingSize, parent: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
        window.isAwaitingOnWindowDetected = true
        allWindowsMap[windowId] = window
        defer { window.isAwaitingOnWindowDetected = false }

        try await debugWindowsIfRecording(window, .cancellable)
        if try await !restoreClosedWindowsCacheIfNeeded(newlyDetectedWindow: window),
           try await !restorePersistedPlacementIfNeeded(newlyDetectedWindow: window)
        {
            await runOnWindowDetected(ifConventional: window)
        }
        return window
    }

    // var description: String {
    //     let description = [
    //         ("title", title),
    //         ("role", axWindow.get(Ax.roleAttr)),
    //         ("subrole", axWindow.get(Ax.subroleAttr)),
    //         ("identifier", axWindow.get(Ax.identifierAttr)),
    //         ("modal", axWindow.get(Ax.modalAttr).map { String($0) } ?? ""),
    //         ("windowId", String(windowId)),
    //     ].map { "\($0.0): '\(String(describing: $0.1))'" }.joined(separator: ", ")
    //     return "Window(\(description))"
    // }

    func isWindowHeuristic(_ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> { // todo cache
        try await macApp.isWindowHeuristic(windowId, windowLevel, cm)
    }

    func isDialogHeuristic(_ windowLevel: MacOsWindowLevel?, _ cm: CancellationMode) async throws -> ResOrTimeout<Bool> { // todo cache
        try await macApp.isDialogHeuristic(windowId, windowLevel, cm)
    }

    func dumpAxInfo(_ cm: CancellationMode) async throws -> [String: Json] {
        try await macApp.dumpWindowAxInfo(windowId: windowId, cm)
    }

    @MainActor func getWindowLevel(_ cm: CancellationMode) async throws -> MacOsWindowLevel? {
        try await macApp.getWindowLevel(windowId, cm)
    }

    override func setNativeFullscreen(_ value: Bool) {
        platform.setNativeFullscreen(value)
    }

    override func setNativeMinimized(_ value: Bool) {
        platform.setNativeMinimized(value)
    }

    // Explicit closes skip capture. A complete refresh has already classified the missing batch.
    @MainActor
    func garbageCollect(skipClosedWindowsCache: Bool) {
        let wasFocused = globalFocus.windowOrNil == self
        let focusHold = workspaceFocusHold(forLeaving: self) // Before unbinding: it needs the window's parent
        if MacWindow.allWindowsMap.removeValue(forKey: windowId) == nil {
            return
        }
        lifeStatus = .dead
        if let focusHold { workspaceFocusHold = focusHold }
        if !skipClosedWindowsCache && NSWorkspace.shared.frontmostApplication?.bundleIdentifier == lockScreenAppBundleId {
            cacheClosedWindowIfNeeded(disappearing: [self], screenLocked: true)
        }
        invalidateClosedWindowsCacheIfNeeded(removing: windowId)
        let parent = unbindFromParent().parent
        let deadWindowWorkspace = parent.nodeWorkspace
        forgetWindowWorkspace(windowId)
        if !(parent is MacosPopupWindowsContainer) { // Popups don't get window-detected either
            broadcastEvent(.windowClosed(
                windowId: windowId,
                workspace: deadWindowWorkspace?.name,
                appBundleId: app.rawAppBundleId,
                appName: app.name,
            ))
        }
        let focus = globalFocus
        if let deadWindowWorkspace, deadWindowWorkspace == focus.workspace ||
            deadWindowWorkspace == prevFocusedWorkspace && prevFocusedWorkspaceDate.distance(to: .now) < 1
        {
            switch parent.cases {
                case .tilingContainer, .floatingWindowsContainer, .macosHiddenAppsWindowsContainer, .macosFullscreenWindowsContainer:
                    let deadWindowFocus = resolveFocusAfterWindowRemoval(
                        wasFocused: wasFocused,
                        previousWindow: previousFocusedWindowOrNil,
                        workspace: deadWindowWorkspace,
                    )
                    _ = setFocus(to: deadWindowFocus)
                    // Guard against "Apple Reminders popup" bug: https://github.com/nikitabobko/AeroSpace/issues/201
                    if focus.windowOrNil?.app.pid != app.pid {
                        // Force focus to fix macOS annoyance with focused apps without windows.
                        //   https://github.com/nikitabobko/AeroSpace/issues/65
                        deadWindowFocus.windowOrNil?.nativeFocus()
                    }
                case .macosPopupWindowsContainer, // Don't switch back on popup destruction
                     .workspace, // Workspace is invalid parent for windows
                     .monitor, // Monitor is invalid parent for windows
                     .workspacesContainer, // WorkspacesContainer is invalid parent for windows
                     .macosMinimizedWindowsContainer: // Don't switch back on minimized windows destruction
                    break
            }
        }
    }

    override func getTitle(_ cm: CancellationMode) async throws -> String { try await macApp.getAxTitle(windowId, cm) ?? "" }
    override func isMacosFullscreen(_ cm: CancellationMode) async throws -> Bool { try await platform.isMacosNativeFullscreen(cm) == .succ(true) }
    override func isMacosMinimized(_ cm: CancellationMode) async throws -> Bool { try await platform.isMacosNativeMinimized(cm) == .succ(true) }
    override func isMacosFullscreenOrTimeout(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        try await platform.isMacosNativeFullscreen(cm).windowFlag
    }
    override func isMacosMinimizedOrTimeout(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        try await platform.isMacosNativeMinimized(cm).windowFlag
    }
    override func getMacosWindowNativeState(_ cm: CancellationMode) async throws -> ResOrTimeout<MacosWindowNativeState> {
        try await platform.getMacosWindowNativeState(cm) ?? .timeout
    }

    @MainActor override func nativeFocus() {
        platform.nativeFocus()
    }

    override func closeAxWindow() {
        garbageCollect(skipClosedWindowsCache: true)
        platform.close()
    }

    @MainActor
    func hideInCorner(_ corner: OptimalHideCorner, on monitor: MonitorInfo? = nil) async throws {
        try await parking.hide(self, in: corner, on: monitor, appId: macApp.appId)
    }

    @MainActor
    func unhideFromCorner() {
        parking.reveal(self)
    }

    override var isHiddenInCorner: Bool { parking.isHidden }

    override func getAxSize(_ cm: CancellationMode) async throws -> CGSize? {
        try await platform.getAxSize(cm)
    }

    override func writeAxFrame(_ topLeft: Point?, _ size: CGSize?, reason: WindowFrameReason, onRejected: FrameRejection?) {
        platform.setAxFrame(
            topLeft, size, reason: reason,
            observedMinimumSize: observedMinimumSize,
            nativeGeometryGeneration: nativeGeometryGeneration,
            onRejected: onRejected,
        )
    }

    override func getAxRect(_ cm: CancellationMode) async throws -> Rect? {
        try await platform.getAxRect(cm)
    }
}

extension Window {
    /// `.timeout` if the window type couldn't be determined. The window is then left where it was
    @MainActor
    func relayoutWindow(on workspace: Workspace, _ cm: CancellationMode, forceTile: Bool = false) async throws -> ResOrTimeout<Void> {
        let data: ResOrTimeout<BindingData> = forceTile
            ? .succ(unbindAndGetBindingDataForNewTilingWindow(workspace, window: self))
            : try await unbindAndGetBindingDataForNewWindow(self.asMacWindow().windowId, self.asMacWindow().macApp, workspace, window: self, cm)
        guard let data = data.valueOrNilIfTimeout else { return .timeout }
        bind(to: data.parent, adaptiveWeight: data.adaptiveWeight, index: data.index)
        return .succ(())
    }
}

// The function is private because it's unsafe. It leaves the window in unbound state
@MainActor
private func unbindAndGetBindingDataForNewWindow(_ windowId: OpaqueWindowId, _ macApp: MacApp, _ workspace: Workspace, window: Window?, _ cm: CancellationMode) async throws -> ResOrTimeout<BindingData> {
    let windowLevel = try await macApp.getWindowLevel(windowId, cm)
    return try await macApp.getAxUiElementWindowType(windowId, windowLevel, cm).map { windowType in
        switch windowType {
            case .popup: BindingData(parent: macosPopupWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            case .dialog: BindingData(parent: workspace.floatingWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
            case .window: unbindAndGetBindingDataForNewTilingWindow(workspace, window: window)
        }
    }
}

// The function is private because it's unsafe. It leaves the window in unbound state
@MainActor
private func unbindAndGetBindingDataForNewTilingWindow(_ workspace: Workspace, window: Window?) -> BindingData {
    window?.unbindFromParent() // It's important to unbind to get correct data from below
    // Insertion follows the last active group. If it just emptied (e.g. leaving fullscreen
    // after an intentional resize), append instead of inserting beside an older focus.
    if let (tilingParent, index) = workspace.mostRecentChild?.mostRecentWindowRecursive?.nearestAliveTilingParent() {
        return BindingData(parent: tilingParent, adaptiveWeight: WEIGHT_AUTO, index: index + 1)
    } else {
        return BindingData(
            parent: workspace.rootTilingContainer,
            adaptiveWeight: WEIGHT_AUTO,
            index: INDEX_BIND_LAST,
        )
    }
}

@MainActor
func bindingDataForNewWindow(_ windowType: AxUiElementWindowType, in workspace: Workspace) -> BindingData {
    return switch windowType {
        case .popup: BindingData(parent: macosPopupWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .dialog: BindingData(parent: workspace.floatingWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
        case .window: unbindAndGetBindingDataForNewTilingWindow(workspace, window: nil)
    }
}

@MainActor
func runOnWindowDetected(ifConventional window: Window) async {
    switch window.windowParentCases {
        case .tilingContainer, .floatingWindowsContainer, .macosMinimizedWindowsContainer,
             .macosFullscreenWindowsContainer, .macosHiddenAppsWindowsContainer:
            let layout = global_layoutForNextDetectedWindow
            global_layoutForNextDetectedWindow = nil
            if let layout {
                await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [layout]))
                    .run(.defaultEnv.withWindowId(window.windowId), .emptyStdin)
            }
            _ = await onWindowDetected(.defaultEnv, CmdIoImpl.emptyStdinIgnoringOut, window)
            if let layout {
                await LayoutCommand(args: LayoutCmdArgs(rawArgs: [], toggleBetween: [layout]))
                    .run(.defaultEnv.withWindowId(window.windowId), .emptyStdin)
            }
        case .macosPopupWindowsContainer, nil:
            break
    }
}

/// Tells `aerospace subscribe` listeners about the window and starts tracking its workspace
@MainActor
func announceDetectedWindow(_ window: Window) {
    broadcastEvent(.windowDetected(
        windowId: window.windowId,
        workspace: window.nodeWorkspace?.name,
        appBundleId: window.app.rawAppBundleId,
        appName: window.app.name,
    ))
    // on-window-detected callbacks may move the window. Remember where it started so the move is reported
    rememberWindowWorkspace(window)
}

@MainActor
func onWindowDetected(_ env: CmdEnv, _ io: CmdIo, _ window: Window) async -> Int32ExitCode {
    announceDetectedWindow(window)
    var lastExitCode = Int32ExitCode.succ
    for callback in config.onWindowDetected where await callback.matches(window) {
        lastExitCode = await callback.run.run(env.withWindowId(window.windowId), io)
        if !callback.checkFurtherCallbacks {
            return lastExitCode
        }
    }
    return lastExitCode
}

extension WindowDetectedCallback {
    @MainActor
    func matches(_ window: Window) async -> Bool {
        switch self.matcher {
            case .legacy(let matcher):
                if let startupMatcher = matcher.duringAeroSpaceStartup, startupMatcher != isStartup {
                    return false
                }
                if let regex = matcher.windowTitleRegexSubstring, (try? await window.getTitle(.nonCancellable))?.contains(caseInsensitiveRegex: regex) != true {
                    return false
                }
                if let appId = matcher.appId, appId != window.app.rawAppBundleId {
                    return false
                }
                if let regex = matcher.appNameRegexSubstring, !(window.app.name ?? "").contains(caseInsensitiveRegex: regex) {
                    return false
                }
                if let workspace = matcher.workspace, workspace != window.nodeWorkspace?.name {
                    return false
                }
                return true
            case .command(let command):
                return await command.run(.defaultEnv.withWindowId(window.windowId), .emptyStdin).exitCode.rawValue == 0
        }
    }
}
