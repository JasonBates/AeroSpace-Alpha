/// The layout, written to disk so that it survives a restart of AeroSpace.
///
/// AeroSpace keeps the tree in memory only. After a restart (an upgrade, a crash, Quit and reopen) every window
/// is detected afresh: 'on-window-detected' callbacks run again and each window lands wherever a brand new window
/// would. The apps never restarted, so their windows are the very same windows, and the user expects them where
/// they were.
///
/// A completed refresh queues the latest changed tree for a background write. The last successful save is
/// applied once at startup, between window detection and the first layout. A window is recognised by its macOS
/// window id together with the process that owns it. macOS window ids are unique only within a login session, and
/// a pid can be reused, so the process's launch time is part of the identity: a window of a restarted app or of
/// an earlier login never matches.
struct PersistedLayout: Codable, Equatable, Sendable {
    static let currentVersion = 1
    var version: Int = PersistedLayout.currentVersion
    var monitors: [PersistedMonitor]
    /// Windows still missing after one restart. Keep no obsolete monitor geometry or tile weights.
    var deferred: [PersistedWindowIdentity: PendingPlacement]?

    var windowCount: Int { monitors.flatMap(\.workspaces).map(\.allWindowIds.count).reduce(0, +) }
}

struct PersistedMonitor: Codable, Equatable, Sendable {
    var topLeftX: Double
    var topLeftY: Double
    var visibleWorkspace: String
    var workspaces: [PersistedWorkspace]
    var displayUUID: String?
}

struct PersistedWorkspace: Codable, Equatable, Sendable {
    var name: String
    var root: PersistedContainer
    var floating: [PersistedWindow]
    /// Windows of hidden apps and macOS native fullscreen windows. They sit outside the tiling tree while in that
    /// state, so they keep their workspace, floating state and width adjustment, but lose their tile
    var parked: [PersistedParkedWindow]
    var displacedHome: DisplacedHome?

    var allWindowIds: [PersistedWindowIdentity] { root.allWindows.map(\.id) + floating.map(\.id) + parked.map(\.id) }
}

struct PersistedContainer: Codable, Equatable, Sendable {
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

enum PersistedNode: Codable, Equatable, Sendable {
    case container(PersistedContainer)
    case window(PersistedWindow)
}

struct PersistedWindow: Codable, Equatable, Sendable {
    var id: PersistedWindowIdentity
    var weight: Double
    /// A delta from the configured width, independent of the tile weight. Absent in older version 1 files.
    var singleWindowWidthAdjustment: Double?
    var floatingFrame: SavedFloatingFrame?
}

struct PersistedParkedWindow: Codable, Equatable, Sendable {
    var id: PersistedWindowIdentity
    var wasFloating: Bool
    var floatingFrame: SavedFloatingFrame?
    var singleWindowWidthAdjustment: Double?
}

// periphery:ignore - the fields are compared and encoded, never read one by one
struct PersistedWindowIdentity: Codable, Hashable, Sendable {
    var nativeWindowId: UInt32
    var pid: Int32
    var bundleId: String?
    /// Milliseconds since 1970. nil when macOS doesn't report a launch time for the process
    var launchedAtMillis: Int64?
}

struct PendingPlacement: Codable, Equatable, Sendable {
    let workspace: String
    let isFloating: Bool
    let singleWindowWidthAdjustment: Double
    let floatingFrame: SavedFloatingFrame?
}
