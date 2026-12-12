import AppKit
import Common

/// The layout, written to disk so that it survives a restart of AeroSpace.
///
/// AeroSpace keeps the tree in memory only. After a restart (an upgrade, a crash, Quit and reopen) every window
/// is detected afresh: 'on-window-detected' callbacks run again and each window lands wherever a brand new window
/// would. The apps never restarted, so their windows are the very same windows, and the user expects them where
/// they were.
///
/// The tree is saved whenever a refresh leaves it changed (not at quit: a crash or a kill never gets there), and
/// applied once at startup, between window detection and the first layout. A window is recognised by its macOS
/// window id together with the process that owns it. macOS window ids are unique only within a login session, and
/// a pid can be reused, so the process's launch time is part of the identity: a window of a restarted app or of
/// an earlier login never matches.
struct PersistedLayout: Codable, Equatable {
    static let currentVersion = 1
    var version: Int = PersistedLayout.currentVersion
    var monitors: [PersistedMonitor]
    /// Windows still missing after one restart. Keep no obsolete monitor geometry or tile weights.
    fileprivate var deferred: [PersistedWindowIdentity: PendingPlacement]?

    var windowCount: Int { monitors.flatMap(\.workspaces).map(\.allWindowIds.count).reduce(0, +) }
}

struct PersistedMonitor: Codable, Equatable {
    var topLeftX: Double
    var topLeftY: Double
    var visibleWorkspace: String
    var workspaces: [PersistedWorkspace]
}

struct PersistedWorkspace: Codable, Equatable {
    var name: String
    var root: PersistedContainer
    var floating: [PersistedWindow]
    /// Windows of hidden apps and macOS native fullscreen windows. They sit outside the tiling tree while in that
    /// state, so they keep their workspace, floating state and width adjustment, but lose their tile
    var parked: [PersistedParkedWindow]

    var allWindowIds: [PersistedWindowIdentity] { root.allWindows.map(\.id) + floating.map(\.id) + parked.map(\.id) }
}

struct PersistedContainer: Codable, Equatable {
    var children: [PersistedNode]
    var layout: String
    var orientation: String
    var weight: Double

    var allWindows: [PersistedWindow] {
        children.flatMap {
            switch $0 {
                case .window(let window): [window]
                case .container(let container): container.allWindows
            }
        }
    }

    /// The container without the windows that can't be found any more, and without the containers that leaves
    /// empty. nil if nothing is left
    func pruned(keeping isPresent: (PersistedWindowIdentity) -> Bool) -> PersistedContainer? {
        let kept: [PersistedNode] = children.compactMap {
            switch $0 {
                case .window(let window): isPresent(window.id) ? .window(window) : nil
                case .container(let container): container.pruned(keeping: isPresent).map(PersistedNode.container)
            }
        }
        if kept.isEmpty { return nil }
        var result = self
        result.children = kept
        return result
    }
}

enum PersistedNode: Codable, Equatable {
    case container(PersistedContainer)
    case window(PersistedWindow)
}

struct PersistedWindow: Codable, Equatable {
    var id: PersistedWindowIdentity
    var weight: Double
    /// A delta from the configured width, independent of the tile weight. Absent in older version 1 files.
    var singleWindowWidthAdjustment: Double?
    var floatingFrame: SavedFloatingFrame?
}

struct PersistedParkedWindow: Codable, Equatable {
    var id: PersistedWindowIdentity
    var wasFloating: Bool
    var floatingFrame: SavedFloatingFrame?
    var singleWindowWidthAdjustment: Double?
}

// periphery:ignore - the fields are compared and encoded, never read one by one
struct PersistedWindowIdentity: Codable, Hashable {
    var nativeWindowId: UInt32
    var pid: Int32
    var bundleId: String?
    /// Milliseconds since 1970. nil when macOS doesn't report a launch time for the process
    var launchedAtMillis: Int64?
}

@MainActor func persistedIdentity(of window: Window) -> PersistedWindowIdentity? {
    guard let nativeWindowId = window.nativeWindowId else { return nil }
    let launchDate = (window.app as? MacApp)?.nsApp.launchDate
    return PersistedWindowIdentity(
        nativeWindowId: nativeWindowId,
        pid: window.app.pid,
        bundleId: window.app.rawAppBundleId,
        launchedAtMillis: launchDate.map { Int64(($0.timeIntervalSince1970 * 1000).rounded()) },
    )
}

// MARK: - Capture

@MainActor func capturePersistedLayout() -> PersistedLayout {
    PersistedLayout(monitors: Monitor.all.compactMap { monitor in
        let container = monitor.getWorkspacesContainerOrCreate()
        let workspaces = container.children.filterIsInstance(of: Workspace.self)
            .map(PersistedWorkspace.init)
            .filter { !$0.allWindowIds.isEmpty }
        if workspaces.isEmpty { return nil }
        let corner = monitor.info.rect.topLeftCorner
        return PersistedMonitor(
            topLeftX: corner.x,
            topLeftY: corner.y,
            visibleWorkspace: container.getVisibleWorkspaceOrCreate(parent: monitor).name,
            workspaces: workspaces,
        )
    })
}

extension PersistedWorkspace {
    @MainActor fileprivate init(_ workspace: Workspace) {
        name = workspace.name
        root = PersistedContainer(workspace.rootTilingContainer)
        floating = workspace.floatingWindows.compactMap(PersistedWindow.init)
        let parkedWindows = workspace.macOsNativeHiddenAppsWindowsContainer.children +
            workspace.macOsNativeFullscreenWindowsContainer.children
        parked = parkedWindows.filterIsInstance(of: Window.self).compactMap { window in
            persistedIdentity(of: window).map {
                PersistedParkedWindow(
                    id: $0,
                    wasFloating: window.layoutReason == .macos(prevParentKind: .floatingWindowsContainer),
                    floatingFrame: window.savedFloatingFrame,
                    singleWindowWidthAdjustment: window.persistedWidthAdjustment,
                )
            }
        }
    }
}

extension PersistedContainer {
    @MainActor fileprivate init(_ container: TilingContainer) {
        children = container.children.compactMap {
            switch $0.nodeCases {
                case .window(let window): PersistedWindow(window).map(PersistedNode.window)
                case .tilingContainer(let child): .container(PersistedContainer(child))
                default: nil
            }
        }
        layout = container.layout.rawValue
        orientation = container.orientation == .h ? "h" : "v"
        weight = frozenWeightOrNil(container) ?? 1
    }

    fileprivate var parsedLayout: Layout { Layout(rawValue: layout) ?? .tiles }
    fileprivate var parsedOrientation: Orientation { orientation == "v" ? .v : .h }
}

extension Window {
    @MainActor fileprivate var persistedWidthAdjustment: Double? {
        singleWindowWidthAdjustment == 0 ? nil : singleWindowWidthAdjustment
    }
}

extension PersistedWindow {
    @MainActor fileprivate init?(_ window: Window) {
        guard let id = persistedIdentity(of: window) else { return nil }
        self.id = id
        weight = frozenWeightOrNil(window) ?? 1
        singleWindowWidthAdjustment = window.persistedWidthAdjustment
        floatingFrame = window.isFloating ? window.savedFloatingFrame : nil
    }
}

// MARK: - Restore

/// Puts the windows that are still around back where the saved layout has them. Returns the windows it placed.
///
/// Windows the saved layout doesn't know stay on the workspace they were detected on, tiled after the restored
/// ones. A window that is currently minimized or taken for a popup is left alone: it isn't part of any workspace.
@MainActor
@discardableResult
func applyPersistedLayout(_ layout: PersistedLayout, to windows: [Window]) async throws -> Set<PersistedWindowIdentity> {
    var present: [PersistedWindowIdentity: Window] = [:]
    let placements = pendingPlacements(of: layout)
    for window in windows {
        guard let id = persistedIdentity(of: window), let placement = placements[id] ?? layout.deferred?[id], window.isRestorableNow else { continue }
        window.restoreWindowState(placement)
        present[id] = window
    }
    if present.isEmpty { return [] }
    // The focus is a window and the workspace it was on. Moving the window to another workspace separates the
    // two, and the focus then falls back to the workspace alone. Focus the window again once it is in place
    let focusedWindow = globalFocus.windowOrNil
    let restoredWindows = present.values.map(ObjectIdentifier.init).toSet()
    let monitorByCorner = globalUnsortedMonitorInfos.grouped { $0.rect.topLeftCorner }
    // A window's parent is a weak reference. The replaced roots must outlive the loop: windows still bound to
    // them belong to workspaces restored later, or are tiled again below
    var replacedRoots: [TilingContainer] = []
    defer { withExtendedLifetime(replacedRoots) {} }

    for monitor in layout.monitors {
        let monitorInfo = monitorByCorner[Point(x: monitor.topLeftX, y: monitor.topLeftY)]?.singleOrNil()
        var restoredOnMonitor = false
        for saved in monitor.workspaces where saved.allWindowIds.contains(where: { present[$0] != nil }) {
            restoredOnMonitor = true
            let workspace = Workspace.get(byName: saved.name)
            _ = monitorInfo?.bindWorkspace(workspace)

            // Tiled windows that were not in the tree when it was saved: parked ones, and ones parked now
            var tileLast: [Window] = []
            let isInTree: (PersistedWindowIdentity) -> Bool = { present[$0]?.isParkedNow == false }
            for tiled in saved.root.allWindows {
                guard let window = present[tiled.id], window.isParkedNow else { continue }
                window.repark(on: workspace, wasFloating: false)
            }
            for window in saved.floating {
                guard let present = present[window.id] else { continue }
                if present.isParkedNow {
                    present.repark(on: workspace, wasFloating: true)
                } else {
                    present.bindAsFloatingWindow(to: workspace)
                }
            }
            for parked in saved.parked {
                guard let window = present[parked.id] else { continue }
                if window.isParkedNow {
                    window.repark(on: workspace, wasFloating: parked.wasFloating)
                } else if parked.wasFloating {
                    window.bindAsFloatingWindow(to: workspace)
                } else {
                    tileLast.append(window)
                }
            }

            if let root = saved.root.pruned(keeping: isInTree) {
                let prevRoot = workspace.rootTilingContainer
                replacedRoots.append(prevRoot)
                let unknown = prevRoot.allLeafWindowsRecursive.filter { !restoredWindows.contains(ObjectIdentifier($0)) }
                prevRoot.unbindFromParent()
                restoreTreeRecursive(root, parent: workspace, index: INDEX_BIND_LAST, present)
                tileLast = unknown + tileLast
            }
            for window in tileLast {
                _ = try await window.relayoutWindow(on: workspace, .cancellable, forceTile: true)
            }
        }
        if restoredOnMonitor {
            _ = monitorInfo?.setVisibleWorkspace(Workspace.get(byName: monitor.visibleWorkspace))
        }
    }
    // A deferred window may already have arrived in the startup enumeration.
    for (id, placement) in layout.deferred ?? [:] where placements[id] == nil {
        try await present[id]?.restorePlacement(placement)
    }
    if let focusedWindow, restoredWindows.contains(ObjectIdentifier(focusedWindow)) {
        _ = focusedWindow.focusWindow()
    }
    return present.keys.toSet()
}

@MainActor
private func restoreTreeRecursive(
    _ saved: PersistedContainer,
    parent: NonLeafTreeNodeObject,
    index: Int,
    _ present: [PersistedWindowIdentity: Window],
) {
    let container = TilingContainer(
        parent: parent,
        adaptiveWeight: saved.weight,
        saved.parsedOrientation,
        saved.parsedLayout,
        index: index,
    )
    for child in saved.children { // Already pruned: every window is present
        switch child {
            case .window(let window):
                present[window.id]?.bind(to: container, adaptiveWeight: window.weight, index: INDEX_BIND_LAST)
            case .container(let child):
                restoreTreeRecursive(child, parent: container, index: INDEX_BIND_LAST, present)
        }
    }
}

extension Window {
    /// In the hidden apps or the native fullscreen container of a workspace
    @MainActor fileprivate var isParkedNow: Bool {
        parent is MacosHiddenAppsWindowsContainer || parent is MacosFullscreenWindowsContainer
    }

    /// Minimized windows and popups belong to no workspace, so there is nowhere to put them back to
    @MainActor fileprivate var isRestorableNow: Bool {
        switch parent {
            case is TilingContainer, is FloatingWindowsContainer: true
            default: isParkedNow
        }
    }

    /// Moves a parked window to the same kind of container on another workspace. normalizeLayoutReason gives it
    /// a tile or floats it, per wasFloating, once the app is shown again or the window leaves fullscreen
    @MainActor fileprivate func repark(on workspace: Workspace, wasFloating: Bool) {
        let target: NonLeafTreeNodeObject = parent is MacosFullscreenWindowsContainer
            ? workspace.macOsNativeFullscreenWindowsContainer
            : workspace.macOsNativeHiddenAppsWindowsContainer
        layoutReason = .macos(prevParentKind: wasFloating ? .floatingWindowsContainer : .tilingContainer)
        bind(to: target, adaptiveWeight: WEIGHT_DOESNT_MATTER, index: INDEX_BIND_LAST)
    }
}

// MARK: - Startup, late windows and saving

private struct PendingPlacement: Codable, Equatable {
    let workspace: String
    let isFloating: Bool
    let singleWindowWidthAdjustment: Double
    let floatingFrame: SavedFloatingFrame?
}

/// The layout read at startup. nil once it has been applied
@MainActor private var layoutToRestore: PersistedLayout? = nil
/// A window on another macOS Space or in a slow app may not appear until after another restart.
@MainActor private var unresolved = UnresolvedPlacements(nil)
/// Saving waits for the startup restore. Otherwise the first refresh would overwrite the saved layout with the
/// one the restart scattered
@MainActor private var isSavingArmed = false
@MainActor private var lastSavedLayout: PersistedLayout? = nil
/// Windows whose 'on-window-detected' was skipped during startup and that listeners have not heard of yet
@MainActor private var awaitingAnnouncement: Set<OpaqueWindowId> = []

private var persistedLayoutUrl: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.orDie()
        .appending(path: aeroSpaceAppId)
        .appending(path: "layout.json")
}

@MainActor private var isLayoutPersistenceOn: Bool {
    config.restoreLayoutOnStartup && !isUnitTest && !serverArgs.isReadOnly
}

/// Call before the first refresh, so that windows detected by it are recognised
@MainActor func loadPersistedLayoutAtStartup() {
    if isLayoutPersistenceOn { loadPersistedLayout(from: persistedLayoutUrl) }
}

/// A missing, unreadable or older-format file is the same as no saved layout
@MainActor func loadPersistedLayout(from url: URL) {
    guard let data = try? Data(contentsOf: url),
          let layout = try? JSONDecoder().decode(PersistedLayout.self, from: data),
          layout.version == PersistedLayout.currentVersion
    else { return }
    layoutToRestore = layout
    unresolved = UnresolvedPlacements(layout)
}

private struct UnresolvedPlacements {
    private var fromTree: [PersistedWindowIdentity: PendingPlacement]
    private var deferred: [PersistedWindowIdentity: PendingPlacement]

    init(_ layout: PersistedLayout?) {
        fromTree = layout.map(pendingPlacements(of:)) ?? [:]
        deferred = layout?.deferred ?? [:]
    }

    var isEmpty: Bool { fromTree.isEmpty && deferred.isEmpty }

    @discardableResult
    mutating func take(_ id: PersistedWindowIdentity) -> PendingPlacement? {
        let previous = deferred.removeValue(forKey: id)
        return fromTree.removeValue(forKey: id) ?? previous
    }

    mutating func carryForward(into layout: inout PersistedLayout) {
        // Only carry placements from an actual tree, never those already given an extra restart.
        if fromTree.isEmpty { return }
        let detected = Set(layout.monitors.flatMap(\.workspaces).flatMap(\.allWindowIds).map(\.nativeWindowId))
        // An ID now owned by another process is no longer missing.
        fromTree = fromTree.filter { !detected.contains($0.key.nativeWindowId) }
        if !fromTree.isEmpty { layout.deferred = fromTree }
    }
}

private func pendingPlacements(of layout: PersistedLayout) -> [PersistedWindowIdentity: PendingPlacement] {
    var result: [PersistedWindowIdentity: PendingPlacement] = [:]
    for workspace in layout.monitors.flatMap(\.workspaces) {
        func record(_ id: PersistedWindowIdentity, floating: Bool, adjustment: Double?, frame: SavedFloatingFrame? = nil) {
            result[id] = PendingPlacement(
                workspace: workspace.name,
                isFloating: floating,
                singleWindowWidthAdjustment: adjustment ?? 0,
                floatingFrame: floating ? frame : nil,
            )
        }
        for window in workspace.root.allWindows { record(window.id, floating: false, adjustment: window.singleWindowWidthAdjustment) }
        for window in workspace.floating {
            record(window.id, floating: true, adjustment: window.singleWindowWidthAdjustment, frame: window.floatingFrame)
        }
        for window in workspace.parked {
            record(window.id, floating: window.wasFloating, adjustment: window.singleWindowWidthAdjustment, frame: window.floatingFrame)
        }
    }
    return result
}

/// Call after the first refresh has detected the windows and before anything lays them out.
/// Returns true if at least one window was put back
@MainActor func restorePersistedLayoutAtStartup() async -> Bool {
    defer { isSavingArmed = true }
    guard let layout = layoutToRestore else { return false }
    layoutToRestore = nil
    let windows = MacWindow.allWindows
    let restored = (try? await applyPersistedLayout(layout, to: windows)) ?? []
    for id in restored { unresolved.take(id) }
    // 'on-window-detected' was skipped for every window the saved layout knows. Listeners still hear of them,
    // with the workspace they ended up on
    for window in windows where awaitingAnnouncement.remove(window.windowId) != nil {
        announceDetectedWindow(window)
    }
    return !restored.isEmpty
}

/// A window that existed before the restart is not a new window: it goes back to its workspace and
/// 'on-window-detected' doesn't run for it. Returns false for every other window
@MainActor func restorePersistedPlacementIfNeeded(newlyDetectedWindow window: Window) async throws -> Bool {
    if unresolved.isEmpty { return false }
    guard let id = persistedIdentity(of: window), let placement = unresolved.take(id) else { return false }
    if layoutToRestore != nil { // Startup: restorePersistedLayoutAtStartup places it, tree and all
        awaitingAnnouncement.insert(window.windowId)
        return true
    }
    guard window.parent is TilingContainer || window.parent is FloatingWindowsContainer else { return false }
    window.restoreWindowState(placement)
    try await window.restorePlacement(placement)
    announceDetectedWindow(window)
    return true
}

extension Window {
    @MainActor fileprivate func restoreWindowState(_ placement: PendingPlacement) {
        singleWindowWidthAdjustment = placement.singleWindowWidthAdjustment
        savedFloatingFrame = placement.isFloating ? placement.floatingFrame : nil
        needsFloatingFrameRestore = savedFloatingFrame != nil
    }

    @MainActor fileprivate func restorePlacement(_ placement: PendingPlacement) async throws {
        let workspace = Workspace.get(byName: placement.workspace)
        if isParkedNow {
            repark(on: workspace, wasFloating: placement.isFloating)
        } else if placement.isFloating {
            bindAsFloatingWindow(to: workspace)
        } else {
            _ = try await relayoutWindow(on: workspace, .cancellable, forceTile: true)
        }
    }
}

/// Call when a refresh has finished
@MainActor func savePersistedLayoutIfChanged() {
    guard isLayoutPersistenceOn else { return }
    // Behind the lock screen every window looks closed
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == lockScreenAppBundleId { return }
    savePersistedLayoutIfChanged(to: persistedLayoutUrl)
}

@MainActor func savePersistedLayoutIfChanged(to url: URL) {
    guard isSavingArmed else { return }
    var layout = capturePersistedLayout()
    // An empty layout restores nothing, and windows also vanish for reasons other than being closed
    if layout.windowCount == 0 { return }
    unresolved.carryForward(into: &layout)
    if layout == lastSavedLayout { return }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    guard let data = try? encoder.encode(layout) else { return }
    do {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        lastSavedLayout = layout
    } catch {
        // Not worth interrupting the user: the cost is windows re-filed after the next restart
    }
}

@MainActor func resetPersistedLayoutStateForTests(pending layout: PersistedLayout? = nil) {
    layoutToRestore = nil
    unresolved = UnresolvedPlacements(layout)
    isSavingArmed = false
    lastSavedLayout = nil
    awaitingAnnouncement = []
}
