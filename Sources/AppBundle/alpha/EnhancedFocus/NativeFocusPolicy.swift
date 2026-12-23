import Common
import Foundation

/// A window closing never changes the workspace. When the focused window leaves a workspace, macOS hands
/// focus to some other window, wherever it is: Cmd-W on a browser window keys the browser's long-lived
/// window on another workspace, and an app that quits with its last window activates the next app. That is
/// fallout of the close, not a request, so the workspace keeps the focus, on its next window or empty, as it
/// would after `aerospace workspace`. The hold ends once macOS's focus is back on the workspace, within
/// milliseconds, so a Cmd-Tab straight after the close is adopted; a second is the most it lasts. A command
/// that moves focus elsewhere ends it too (the workspace no longer matches), and so does a click.
struct WorkspaceFocusHold: Equatable {
    let workspaceName: String
    let since: Date

    func hasExpired(at now: Date) -> Bool { since.distance(to: now) >= 1 }

    func rejects(currentWorkspace: String?, nativeWorkspace: String?, now: Date) -> Bool {
        !hasExpired(at: now) && workspaceName == currentWorkspace && nativeWorkspace != currentWorkspace
    }

    func hasSettled(windowId: OpaqueWindowId?, workspace: String?, aeroSpaceIsFrontmost: Bool) -> Bool {
        windowId == nil ? aeroSpaceIsFrontmost : workspaceName == workspace
    }
}

/// Decisions depend on values sampled by the adapter. Never retain live windows
/// or perform AX calls here. A rejected reading is reconsidered after the hold.
struct NativeFocusPolicy {
    enum Action: Equatable {
        case unchanged
        case keepWorkspace
        case considerAdoption
    }

    private struct Reading {
        enum Outcome { case adopted, ignored, held }
        let windowId: OpaqueWindowId?
        let outcome: Outcome
        var held: Bool { outcome == .held }
    }

    var hold: WorkspaceFocusHold?
    private var last: Reading?

    // The last native reading is evidence of a switch within an app only if
    // it agreed with Alpha. A held or ignored reading still suppresses duplicates.
    var lastAdoptedWindowId: OpaqueWindowId? { last?.outcome == .adopted ? last?.windowId : nil }

    mutating func invalidateReading() { last = nil }

    mutating func observe(
        _ windowId: OpaqueWindowId?,
        currentWorkspace: String?,
        nativeWorkspace: String?,
        aeroSpaceIsFrontmost: Bool,
        now: Date,
    ) -> Action {
        if hold?.hasExpired(at: now) == true { hold = nil }
        let held = windowId != nil && hold?.rejects(currentWorkspace: currentWorkspace, nativeWorkspace: nativeWorkspace, now: now) == true
        // AeroSpace can become frontmost between two reports of no focused
        // window. End the hold even when there is no new window to adopt.
        if hold?.hasSettled(windowId: windowId, workspace: nativeWorkspace, aeroSpaceIsFrontmost: aeroSpaceIsFrontmost) == true {
            hold = nil
        }
        if let last, last.windowId == windowId, last.held == held { return .unchanged }
        if held {
            last = Reading(windowId: windowId, outcome: .held)
            return .keepWorkspace
        }
        return .considerAdoption
    }

    /// A window that cannot be focused yet must be retried on the next observation.
    mutating func acknowledge(_ windowId: OpaqueWindowId?, adopted: Bool = true) {
        last = Reading(windowId: windowId, outcome: adopted ? .adopted : .ignored)
    }
}
