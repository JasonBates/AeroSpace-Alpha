import Common
import OrderedCollections

/// The main actor serializes individual pieces of work, but yields during an AX read.
/// Keep ownership until the entire session returns, including cancellation cleanup.
/// At most one pending refresh survives a burst. Interactive requests run first, in order.
@MainActor
final class DesktopSessionCoordinator {
    enum Request {
        case event
        case retry
    }

    private typealias Refresh = @MainActor () async -> Void
    private(set) var active: Task<Void, Never>?
    private var runningRefresh: Refresh?
    private var pending: Refresh?
    private var interactive = false
    private var waiters = OrderedDictionary<UniqueToken, CheckedContinuation<Void, any Error>>()
    private var reportWakeup: AwaitableOneTimeBroadcastLatch?

    // A refresh can yield while a window is temporarily unbound. Only a
    // synchronous read on the main actor can use this check without racing.
    var isIdle: Bool { !interactive && active == nil && pending == nil }

    /// A bulk read can arrive during a command, its refresh, or a replacement
    /// refresh. Observe those handoffs without cancelling work or taking a FIFO
    /// slot. Under sustained churn the caller falls back to a normal session.
    func waitForReport() async throws {
        var waitedForCommand = false
        var remainingRefreshes = 2
        while !isIdle {
            if interactive {
                guard !waitedForCommand else { return }
                waitedForCommand = true
            } else {
                guard remainingRefreshes > 0 else { return }
                remainingRefreshes -= 1
            }
            let wakeup = reportWakeup ?? AwaitableOneTimeBroadcastLatch()
            reportWakeup = wakeup
            try await wakeup.await(.cancellable)
            try Task.checkCancellation()
        }
    }

    func schedule(_ request: Request, _ refresh: @escaping @MainActor () async -> Void) {
        switch request {
            case .event:
                pending = refresh
                active?.cancel()
            case .retry:
                if pending == nil { pending = refresh }
        }
        startNextIfIdle()
    }

    /// Enter only at the boundary of a new command, gesture or startup session.
    /// Nested shell commands and callbacks run inline under the caller's ownership.
    /// An unstructured task inherits task locals, but must queue as a new session.
    func runInteractive<T>(_ body: @MainActor () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        if interactive || active != nil {
            // A cancelled gesture may leave without requesting another refresh.
            if pending == nil { pending = runningRefresh }
            active?.cancel()
            let id = UniqueToken()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                    if Task.isCancelled {
                        continuation.resume(throwing: CancellationError())
                    } else {
                        waiters[id] = continuation
                    }
                }
            } onCancel: {
                Task.startUnstructured { @MainActor in
                    self.waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
                }
            }
        } else {
            interactive = true
        }
        defer {
            interactive = false
            startNextIfIdle()
        }
        // Cancellation can race a handoff. Release the reservation even in that case.
        try Task.checkCancellation()
        return try await body()
    }

    private func startNextIfIdle() {
        guard !interactive, active == nil else { return }
        if let wakeup = reportWakeup {
            reportWakeup = nil
            Task.startUnstructured { await wakeup.signalToAll() }
        }
        if !waiters.isEmpty {
            // Reserve the slot before resuming so a new arrival cannot jump the queue.
            interactive = true
            waiters.removeFirst().value.resume()
        } else if let refresh = pending {
            pending = nil
            runningRefresh = refresh
            active = Task.startUnstructured { @MainActor [self] in
                if !Task.isCancelled { await refresh() }
                active = nil
                runningRefresh = nil
                startNextIfIdle()
            }
        }
    }
}

/// Run after a successful complete layout, never mid-rebinding. Traversal uses existing
/// children only. Resolving focus or lazy container accessors here can change the model.
@MainActor
func desktopBindingsAreConsistent(
    workspaces: [Workspace],
    parked: [Window],
    registered: [Window],
) -> Bool {
    var ids = Set<OpaqueWindowId>()
    var members = Set<ObjectIdentifier>()
    guard Set(workspaces.map(\.name)).count == workspaces.count else { return false }
    for workspace in workspaces {
        guard workspace.parent is WorkspacesContainer else { return false }
        for window in workspace.allLeafWindowsRecursive {
            guard window.nodeWorkspace === workspace, ids.insert(window.windowId).inserted else { return false }
            members.insert(ObjectIdentifier(window))
        }
    }
    for window in parked {
        guard window.isBound, window.nodeWorkspace == nil, ids.insert(window.windowId).inserted else { return false }
        members.insert(ObjectIdentifier(window))
    }
    return members.count == registered.count && members == Set(registered.map(ObjectIdentifier.init))
}
