import AppKit
import Common

typealias FrameRejection = @MainActor @Sendable () -> Void

open class Window: TreeNode, Hashable {
    let windowId: OpaqueWindowId
    let app: any AbstractApp
    var lastFloatingSize: CGSize?
    // Retain the last normal frame while the window is parked or temporarily in Focus Mode.
    var savedFloatingFrame: SavedFloatingFrame?
    var needsFloatingFrameRestore = false
    /// The window is already bound to the tree, but its `on-window-detected` callbacks haven't
    /// run yet. Until they have, its place in the tree isn't settled: a callback may still move it
    /// to another workspace, or make it floating. Laying it out in the meantime applies geometry
    /// that is about to be thrown away, and takes space away from its siblings for a frame.
    var isAwaitingOnWindowDetected: Bool = false
    var isFullscreen: Bool = false
    var noOuterGapsInFullscreen: Bool = false
    var layoutReason: LayoutReason = .standard
    // Manual width adjustment shared by lone-window layout and Focus Mode.
    var singleWindowWidthAdjustment: CGFloat = 0
    // Height adjustment applies only in Focus Mode and follows this window.
    var focusModeHeightAdjustment: CGFloat = 0
    // The app's own minimum frame, learned from frames it refused. See ObservedMinimumSize
    var observedMinimumSize = ObservedMinimumSize()

    func singleWindowWidth(base: CGFloat, available: CGFloat) -> CGFloat {
        clampedSingleWindowWidth(base + singleWindowWidthAdjustment, available: available)
    }

    func clampedSingleWindowWidth(_ width: CGFloat, available: CGFloat) -> CGFloat {
        min(available, max(tiledMinimumWidth(floor: 200), width))
    }

    var lifeStatus: WindowLifeStatus = .alive {
        didSet {
            if lifeStatus != oldValue { lastAppliedLayoutPhysicalRect = nil }
        }
    }

    /// Native tabs share logical state and placement, but their physical geometry and app minima
    /// belong to the specific macOS window. Pending minimum confirmations must expire on remap.
    var nativeGeometryGeneration = 0
    func invalidateNativeWindowGeometry() {
        nativeGeometryGeneration += 1
        savedFloatingFrame = nil
        needsFloatingFrameRestore = false
        lastAppliedLayoutPhysicalRect = nil
        observedMinimumSize = ObservedMinimumSize()
    }

    var nativeWindowId: UInt32? { (self as? MacWindow).flatMap { $0.macApp.nativeWindowId(of: windowId) } }

    var onScreenFrame: Rect? {
        nativeWindowId.flatMap { WindowServerWindow(id: $0, pid: app.pid).frame() }
    }

    @MainActor
    init(id: OpaqueWindowId, _ app: any AbstractApp, lastFloatingSize: CGSize?, parent: NonLeafTreeNodeObject, adaptiveWeight: CGFloat, index: Int) {
        self.windowId = id
        self.app = app
        self.lastFloatingSize = lastFloatingSize
        super.init(parent: parent, adaptiveWeight: adaptiveWeight, index: index)
    }

    @MainActor static func get(byId windowId: OpaqueWindowId) -> Window? { // todo make non optional
        isUnitTest
            ? Workspace.all.flatMap { $0.allLeafWindowsRecursive }.first(where: { $0.windowId == windowId })
            : MacWindow.allWindowsMap[windowId]
    }

    @MainActor static func get(byNativeId nativeWindowId: UInt32, pid: pid_t) -> Window? {
        MacApp.allAppsMap[pid]?.opaqueWindowId(of: nativeWindowId).flatMap { get(byId: $0) }
    }

    @MainActor
    func closeAxWindow() { die("Not implemented") }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(windowId)
    }

    func getAxSize(_ cm: CancellationMode) async throws -> CGSize? { die("Not implemented") }
    func getTitle(_ cm: CancellationMode) async throws -> String { die("Not implemented") }
    func isMacosFullscreen(_ cm: CancellationMode) async throws -> Bool { false }
    func isMacosMinimized(_ cm: CancellationMode) async throws -> Bool { false } // todo replace with enum MacOsWindowNativeState { normal, fullscreen, invisible }
    /// Like isMacosFullscreen, which reads a timeout as false, but tells the timeout apart
    func isMacosFullscreenOrTimeout(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool> { .res(try await isMacosFullscreen(cm)) }
    /// Like isMacosMinimized, which reads a timeout as false, but tells the timeout apart
    func isMacosMinimizedOrTimeout(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool> { .res(try await isMacosMinimized(cm)) }
    func setNativeFullscreen(_ value: Bool) { die("Not implemented") }
    func setNativeMinimized(_ value: Bool) { die("Not implemented") }

    func getMacosWindowNativeState(_ cm: CancellationMode) async throws -> ResOrTimeout<MacosWindowNativeState> {
        guard case .res(let fullscreen) = try await isMacosFullscreenOrTimeout(cm) else { return .timeout }
        if fullscreen { return .res(.nativeFullscreen) }
        return try await isMacosMinimizedOrTimeout(cm).map { $0 ? .nativeMinimized : .normal }
    }

    /// When Alpha last moved the window off screen. Some apps key a window in response (see isParkingEcho)
    var parkedAt: Date? = nil
    var isHiddenInCorner: Bool { die("Not implemented") }
    @MainActor func nativeFocus() { die("Not implemented") }
    func getAxRect(_ cm: CancellationMode) async throws -> Rect? { die("Not implemented") }
    func getCenter(_ cm: CancellationMode) async throws -> Point? { try await getAxRect(cm)?.center }

    @MainActor private(set) var frameWriteRevision = 0
    private enum TileRetry {
        case immediate, afterResponse
        case awaitingResponse(until: ContinuousClock.Instant)
        case cooldown(until: ContinuousClock.Instant)
    }
    @MainActor private var tileRetry: TileRetry?

    @MainActor
    final func nativeStateResponded() {
        if case .awaitingResponse = tileRetry { tileRetry = .afterResponse }
    }

    @MainActor
    final func applyTiledFrame(_ frame: Rect, now: @autoclosure () -> ContinuousClock.Instant = .now) {
        let changed = lastAppliedLayoutPhysicalRect != frame
        let retry = changed ? nil : tileRetry
        if !changed {
            switch retry {
                case nil: return
                case .awaitingResponse(let until), .cooldown(let until):
                    guard now() >= until else { return }
                case .immediate, .afterResponse: break
            }
        }
        lastAppliedLayoutPhysicalRect = frame
        beginFrameWrite()
        let revision = frameWriteRevision
        let generation = nativeGeometryGeneration
        writeAxFrame(frame.topLeftCorner, frame.size, reason: changed ? .tile : .retry) { [weak self] in
            guard let self, frameWriteRevision == revision, nativeGeometryGeneration == generation,
                  lifeStatus == .alive, parent is TilingContainer, lastAppliedLayoutPhysicalRect == frame
            else { return }
            switch retry {
                case nil:
                    tileRetry = .immediate
                    if !isUnitTest && currentlyManipulatedWithMouseWindowId == nil {
                        scheduleCancellableCompleteRefreshSession(.ax("frameWriteRejected"), request: .retry)
                    }
                case .immediate:
                    // Ask for a native state check. Independent layouts that do not
                    // read native state can still retry after the first backoff.
                    tileRetry = .awaitingResponse(until: .now + .seconds(enumerationRetryDelaySeconds(attempt: 0)))
                    scheduleEnumerationRetry(.window(windowId))
                case .awaitingResponse:
                    // A standalone probe can fail while the app is still hung. Keep
                    // the first confirmed response eligible for immediate recovery.
                    tileRetry = .awaitingResponse(until: .now + .seconds(30))
                case .afterResponse, .cooldown:
                    // A responsive app may still refuse this size. Only probe on a later
                    // unrelated layout, never schedule a refresh from the probe itself.
                    tileRetry = .cooldown(until: .now + .seconds(30))
            }
        }
    }

    @MainActor
    private func beginFrameWrite() {
        frameWriteRevision += 1
        tileRetry = nil
    }

    @MainActor
    final func setAxFrame(_ topLeft: Point?, _ size: CGSize?, reason: WindowFrameReason = .direct) {
        beginFrameWrite()
        writeAxFrame(topLeft, size, reason: reason, onRejected: nil)
    }

    @MainActor
    func writeAxFrame(_ topLeft: Point?, _ size: CGSize?, reason: WindowFrameReason, onRejected: FrameRejection?) { die("Not implemented") }
}

enum MacosWindowNativeState: Sendable {
    case normal
    case nativeMinimized
    case nativeFullscreen
}

enum LayoutReason: Equatable {
    case standard
    /// Reason for the cur temp layout is macOS native fullscreen, minimize, or hide
    case macos(prevParentKind: WindowParentCases.Kind)
}

extension Window {
    var isFloating: Bool { // todo drop. It will be a source of bugs when sticky is introduced
        switch windowParentCases {
            case .floatingWindowsContainer: true
            case .macosFullscreenWindowsContainer: false
            case .macosHiddenAppsWindowsContainer: false
            case .macosMinimizedWindowsContainer: false
            case .macosPopupWindowsContainer: false
            case .tilingContainer: false
            case nil: false
        }
    }

    @discardableResult
    @MainActor
    func bindAsFloatingWindow(to workspace: Workspace) -> BindingData? {
        bind(to: workspace.floatingWindowsContainer, adaptiveWeight: WEIGHT_AUTO, index: INDEX_BIND_LAST)
    }

    func asMacWindow() -> MacWindow { self as! MacWindow }
}
