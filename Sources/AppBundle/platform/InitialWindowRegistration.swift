import AppKit
import Common

/// The app may replace a native tab or a launch request may expire while AX reads
/// are suspended. Capture the identities first and defer the claim until insertion.
@MainActor
struct InitialWindowRegistration {
    private let macApp: MacApp
    private let windowId: OpaqueWindowId
    private let nativeIdBeforeReads: UInt32?
    private let launchToken: UUID?
    private let fallbackWorkspace: Workspace
    private let possibleDropCenter: Point?
    private let reads: InitialWindowRegistrationReads
    let floatingSize: CGSize?

    init?(windowId: OpaqueWindowId, macApp: MacApp) async throws {
        let bundleId = macApp.rawAppBundleId ?? ""
        let launchToken = launchPlacement.candidateToken(bundleId: bundleId)
        let nativeIdBeforeReads = macApp.nativeWindowId(of: windowId)
        let platform = MacWindowOperations(app: macApp, windowId: windowId)
        let rect = try await platform.getAxRect(.cancellable)
        let fallbackWorkspace = isStartup
            ? (rect?.center.monitorApproximation ?? mainMonitorInfo).visibleWorkspace
            : globalFocus.workspace
        self.possibleDropCenter = isStartup || launchToken != nil ? nil : rect?.center
        let windowLevel = try await macApp.getWindowLevel(windowId, .cancellable)
        guard case .res(let reads) = try await readForInitialWindowRegistration(
            hasLaunchRequest: launchToken != nil,
            windowType: { try await macApp.getAxUiElementWindowType(windowId, windowLevel, .cancellable) },
            isMinimized: { try await platform.isMacosNativeMinimized(.cancellable) },
            isFullscreen: { try await platform.isMacosNativeFullscreen(.cancellable) },
        ) else {
            return nil
        }
        self.macApp = macApp
        self.windowId = windowId
        self.nativeIdBeforeReads = nativeIdBeforeReads
        self.launchToken = launchToken
        self.fallbackWorkspace = fallbackWorkspace
        self.reads = reads
        self.floatingSize = rect?.size
    }

    /// Call only after checking cancellation and confirming the logical ID is still unregistered.
    func claimBinding() -> BindingData? {
        guard isInitialWindowRegistrationCurrent(nativeIdBeforeReads: nativeIdBeforeReads, nativeIdAfterReads: macApp.nativeWindowId(of: windowId)) else {
            return nil
        }
        // A newer gesture or a delayed AX response can invalidate the original drop.
        let dropWorkspace = possibleDropCenter.flatMap { macApp.placementForTab(windowId)?.target(at: $0) }
        if let nativeIdBeforeReads { macApp.finishTabPlacement(nativeIdBeforeReads) }
        if dropWorkspace != nil { checkTileAfterTabDrop(windowId) }
        let snapshot = macApp.launchPlacementSnapshot
        let observation = launchWindowProcessIdentity(macApp.nsApp).map { identity in
            LaunchWindowObservation(
                process: identity,
                windowId: windowId,
                windowType: reads.windowType,
                isAliveAndComplete: !macApp.isGone && snapshot?.incomplete == false && snapshot?.windows[windowId] == .alive,
                nativeMappingIsStable: nativeIdBeforeReads != nil && nativeIdBeforeReads == macApp.nativeWindowId(of: windowId),
                isHidden: macApp.nsApp.isHidden,
                isMinimized: reads.isMinimized,
                isFullscreen: reads.isFullscreen,
                isRegistered: false,
                restoresClosedWindow: isClosedWindowCached(windowId),
            )
        }
        return initialWindowBindingData(
            windowType: reads.windowType,
            fallbackWorkspace: dropWorkspace ?? fallbackWorkspace,
            placement: launchPlacement,
            bundleId: macApp.rawAppBundleId ?? "",
            token: launchToken,
            observation: observation,
        )
    }
}

struct InitialWindowRegistrationReads: Equatable {
    let windowType: AxUiElementWindowType
    /// Read only when a launch request is pending: the launched window is placed only if it is neither
    let isMinimized: Bool?
    let isFullscreen: Bool?
}

/// The AX reads a new window is filed by, in order, stopping at the first timeout. A timed out read would file
/// the window for good on a guess: a normal window floated as a dialog (upstream 2a0035f5), or a launched window
/// left off its launch workspace. On `.timeout` the window is registered on a later refresh, once the app answers
@MainActor
func readForInitialWindowRegistration(
    hasLaunchRequest: Bool,
    windowType: () async throws -> ResOrTimeout<AxUiElementWindowType>,
    isMinimized: () async throws -> ResOrTimeout<Bool?>,
    isFullscreen: () async throws -> ResOrTimeout<Bool?>,
) async throws -> ResOrTimeout<InitialWindowRegistrationReads> {
    guard case .res(let windowType) = try await windowType() else { return .timeout }
    guard hasLaunchRequest else { return .res(InitialWindowRegistrationReads(windowType: windowType, isMinimized: nil, isFullscreen: nil)) }
    guard case .res(let minimized) = try await isMinimized(),
          case .res(let fullscreen) = try await isFullscreen() else { return .timeout }
    return .res(InitialWindowRegistrationReads(windowType: windowType, isMinimized: minimized, isFullscreen: fullscreen))
}

/// AX replies can belong to a native backing window displaced during a tab remap.
/// A stale logical ID must not be inserted even when no launch request is active.
func isInitialWindowRegistrationCurrent(nativeIdBeforeReads: UInt32?, nativeIdAfterReads: UInt32?) -> Bool {
    nativeIdBeforeReads != nil && nativeIdBeforeReads == nativeIdAfterReads
}

/// Resolve the launch request at insertion time so an expired request cannot move a window.
@MainActor
func initialWindowBindingData(
    windowType: AxUiElementWindowType,
    fallbackWorkspace: Workspace,
    placement: LaunchPlacement,
    bundleId: String,
    token: UUID?,
    observation: LaunchWindowObservation?,
) -> BindingData {
    let launchWorkspace = observation.flatMap { placement.claim(bundleId: bundleId, token: token, observation: $0) }
    let workspace = launchWorkspace.map { Workspace.get(byName: $0) } ?? fallbackWorkspace
    return bindingDataForNewWindow(windowType, in: workspace)
}
