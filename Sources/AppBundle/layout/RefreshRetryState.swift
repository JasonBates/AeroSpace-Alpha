import Common
import Foundation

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

/// When the refresh retry runs, and how long each cause waits. A state machine without clock or tasks of its own:
/// scheduleEnumerationRetry arms the one timer it asks for, and runHeavyCompleteRefreshSession reports sessions.
///
/// - A retry never cancels a running complete refresh session. One that comes due meanwhile runs when the session
///   ends. Otherwise, while an app is hung, a session that takes longer than the retry delay (every read of the hung
///   app costs the whole timeout) would be cancelled by the retry, and the next one too, so no session would ever
///   reach the layout.
/// - Each cause backs off on its own, by the retries fired for it: 1, 2, 4 ... 30 seconds while it persists, whether
///   or not sessions complete in between. A cause not seen during a complete session is resolved and starts afresh.
///   So one stuck window or app backs off without making a new, transient timeout elsewhere wait as long.
struct RefreshRetryState {
    /// Process-lifetime totals. Requests can coalesce into one timer or resolve before it fires.
    /// Keep only aggregate counts, never app or window identifiers.
    struct Totals: Codable, Equatable {
        var completedRefreshes = 0
        var cancelledRefreshes = 0
        var appRetryRequests = 0
        var windowRetryRequests = 0
        var nativeTabRetryRequests = 0
        var retryBatches = 0
    }

    private(set) var totals = Totals()
    private var attempts: [RefreshRetryCause: Int] = [:]
    private var awaitingRetry: Set<RefreshRetryCause> = []
    private var seenSinceCompletedSession: Set<RefreshRetryCause> = []
    private var due: ContinuousClock.Instant? = nil
    private var runningSessions = 0
    private var isRetryWanted = false

    /// Returns the time to (re)arm the timer for, or nil if the pending retry already comes early enough
    mutating func requested(_ cause: RefreshRetryCause, now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        switch cause {
            case .app: totals.appRetryRequests += 1
            case .window: totals.windowRetryRequests += 1
            case .nativeWindow: totals.nativeTabRetryRequests += 1
        }
        awaitingRetry.insert(cause)
        seenSinceCompletedSession.insert(cause)
        if isRetryWanted { return nil } // Runs as soon as the current session ends
        let newDue = now + .seconds(enumerationRetryDelaySeconds(attempt: attempts[cause, default: 0]))
        if let due, due <= newDue { return nil }
        due = newDue
        return newDue
    }

    /// The timer fired. Returns true if a session should start now, false if it waits for the running one to end
    mutating func retryFired() -> Bool {
        due = nil
        // A normal refresh may have settled every cause while this timer slept.
        guard !awaitingRetry.isEmpty else { return false }
        totals.retryBatches += 1
        for cause in awaitingRetry { attempts[cause, default: 0] += 1 }
        awaitingRetry = []
        if runningSessions > 0 {
            isRetryWanted = true
            return false
        }
        return true
    }

    mutating func sessionStarted() {
        runningSessions += 1
    }

    /// `completed` is false for a cancelled session. Returns true if the retry that came due meanwhile should start now
    mutating func sessionEnded(completed: Bool) -> Bool {
        runningSessions = max(0, runningSessions - 1)
        if completed {
            totals.completedRefreshes += 1
            attempts = attempts.filter { seenSinceCompletedSession.contains($0.key) }
            // Otherwise the old timer would recreate a resolved cause's backoff.
            awaitingRetry.formIntersection(seenSinceCompletedSession)
            if awaitingRetry.isEmpty { due = nil }
            seenSinceCompletedSession = []
        } else {
            totals.cancelledRefreshes += 1
        }
        guard runningSessions == 0, isRetryWanted else { return false }
        isRetryWanted = false
        return true
    }
}
