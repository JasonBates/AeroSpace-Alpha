import Common

/// Only one scheduled full refresh can mutate the tree at once. Keep at most one successor,
/// even if an app reports a burst of AX events while an older read is still unwinding.
@MainActor
final class RefreshScheduler {
    enum Request {
        case event
        case retry
    }

    private(set) var active: Task<Void, Never>?
    private var pending: (@MainActor () async -> Void)?

    func schedule(_ request: Request, _ refresh: @escaping @MainActor () async -> Void) {
        if let active {
            switch request {
                case .event:
                    pending = refresh
                    active.cancel()
                case .retry:
                    // A pending event will do a full layout too. Never interrupt it for a retry.
                    if pending == nil { pending = refresh }
            }
            return
        }

        active = Task.startUnstructured { @MainActor [self] in
            if !Task.isCancelled { await refresh() }
            active = nil
            if let pending {
                self.pending = nil
                schedule(.event, pending)
            }
        }
    }
}
