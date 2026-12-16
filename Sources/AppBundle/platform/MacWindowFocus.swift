import AppKit
import Common
import PrivateApi

// UserDefaults keys for the best-effort private-focus-API crash guard (see checkFocusPrivateApiCrashGuard
// in initAppBundle.swift). https://github.com/nikitabobko/AeroSpace/issues/101
let privateFocusApiInUseKey = "private-focus-api-in-use"
let privateFocusApiDisabledKey = "private-focus-api-disabled-after-crash"

// #101 also reproduces with "Displays have separate Spaces" off. Keep the existing
// single-window shortcut there, but target the exact window if the app can have a sibling.
func shouldUsePrivateFocus(
    monitorCount: Int,
    separateSpaces: Bool,
    windowCount: Int,
    disabledAfterCrash: Bool,
    disabledForProcess: Bool,
) -> Bool {
    monitorCount > 1 && (separateSpaces || windowCount != 1) && !disabledAfterCrash && !disabledForProcess
}

extension MacWindowOperations {
    @MainActor private static var focusJob: RunLoopJob? = nil
    @MainActor fileprivate static var isPrivateFocusDisabledForProcess = false
    @MainActor fileprivate static var privateFocusConsecutiveFailures = 0

    @MainActor func nativeFocus() {
        let trace = WindowTrace.begin(.nativeFocus, windowId)
        if serverArgs.isReadOnly { trace?.finish(.readOnly); return }
        let nsApp = app.nsApp
        MacWindowOperations.focusJob?.cancel()
        let monitorCount = NSScreen.screens.count
        let separateSpaces = NSScreen.screensHaveSeparateSpaces
        let usePrivateFocus = shouldUsePrivateFocus(
            monitorCount: monitorCount,
            separateSpaces: separateSpaces,
            windowCount: app.windowsCount,
            disabledAfterCrash: UserDefaults.standard.bool(forKey: privateFocusApiDisabledKey),
            disabledForProcess: MacWindowOperations.isPrivateFocusDisabledForProcess,
        )
        if usePrivateFocus, aeroPrivateFocusAvailable() {
            guard let nativeWindowId = app.nativeWindowId(of: windowId) else { trace?.finish(.missing); return }
            MacWindowOperations.focusJob = app.submitWindowWrite(windowId, .focus, trace: trace) { [pid = app.pid, nsApp] window, _, job in
                // Raising/activating a minimized window un-miniaturizes it on macOS. The caller's view of
                // the window (e.g. still parented to its old tiling container, mid-race with
                // normalizeLayoutReason) can be stale, so re-check the live AX attribute right before
                // acting instead of trusting state computed earlier in the same event.
                guard case .res(let minimized) = window.getIndividual(Ax.minimizedAttr) else { return .timeout }
                if minimized == true { return .skipped }
                let didFocus = try performPrivateFocus(job: job, makeKey: {
                    UserDefaults.standard.set(true, forKey: privateFocusApiInUseKey)
                    defer { UserDefaults.standard.set(false, forKey: privateFocusApiInUseKey) }
                    return aeroMakeKeyWindow(pid, nativeWindowId)
                }, raise: { AXUIElementPerformAction(window, kAXRaiseAction as CFString) })
                if didFocus {
                    Task.startUnstructured { @MainActor in recordPrivateFocusSuccess() }
                } else {
                    // A single failure can be transient (e.g. the app is quitting), so fall back for this
                    // request only; the private path is switched off after several failures in a row.
                    Task.startUnstructured { @MainActor in recordPrivateFocusFailure() }
                    try performNativeFocus(
                        job: job,
                        setMain: { window.set(Ax.isMainAttr, true) },
                        raise: { AXUIElementPerformAction(window, kAXRaiseAction as CFString) },
                        activate: { nsApp.activateForFocus() },
                    )
                }
                return .dispatched
            }
            return
        } else if usePrivateFocus {
            disablePrivateFocusForProcess(reason: "the SkyLight symbols are unavailable")
        }
        // Performance optimization. If possible avoid doing AX requests
        // (important for apps which are slow at responding even such basic AX requests. E.g. Godot)
        // Beware of the macOS bug: https://github.com/nikitabobko/AeroSpace/issues/101
        if (!separateSpaces || monitorCount == 1) &&
            (app.lastFocusedNativeWindowOpaqueId == windowId || app.windowsCount == 1)
        {
            nsApp.activateForFocus()
            trace?.finish(.dispatched)
        } else {
            MacWindowOperations.focusJob = app.submitWindowWrite(windowId, .focus, trace: trace) { [nsApp] window, _, job in
                // See the matching guard in the private-focus branch above: re-check live state, not stale caller state.
                guard case .res(let minimized) = window.getIndividual(Ax.minimizedAttr) else { return .timeout }
                if minimized == true { return .skipped }
                // Raise firstly to make sure that by the time we activate the app, the window would be already on top
                try performNativeFocus(
                    job: job,
                    setMain: { window.set(Ax.isMainAttr, true) },
                    raise: { AXUIElementPerformAction(window, kAXRaiseAction as CFString) },
                    activate: {
                        nsApp.activateForFocus()
                    },
                )
                return .dispatched
            }
        }
    }
}

/// Consecutive private-focus failures tolerated before the private path is switched off for the process.
private let privateFocusFailureLimit = 3

@MainActor private func recordPrivateFocusSuccess() {
    MacWindowOperations.privateFocusConsecutiveFailures = 0
}

@MainActor private func recordPrivateFocusFailure() {
    MacWindowOperations.privateFocusConsecutiveFailures += 1
    if MacWindowOperations.privateFocusConsecutiveFailures >= privateFocusFailureLimit {
        disablePrivateFocusForProcess(reason: "\(privateFocusFailureLimit) consecutive calls failed")
    }
}

@MainActor private func disablePrivateFocusForProcess(reason: String) {
    guard !MacWindowOperations.isPrivateFocusDisabledForProcess else { return }
    MacWindowOperations.isPrivateFocusDisabledForProcess = true
    eprint("Private SkyLight focus disabled for this process (\(reason)); using the public focus path. Restart AeroSpace to retry")
}

extension NSRunningApplication {
    func activateForFocus() {
        if #available(macOS 14, *) {
            activate()
        } else {
            activate(options: .activateIgnoringOtherApps)
        }
    }
}

func performPrivateFocus(job: RunLoopJob, makeKey: () -> Bool, raise: () -> Void) throws -> Bool {
    try job.checkCancellation()
    let didFocus = makeKey()
    try job.checkCancellation()
    if didFocus { raise() }
    return didFocus
}

func performNativeFocus(
    job: RunLoopJob,
    setMain: () -> Void,
    raise: () -> Void,
    activate: () -> Void,
) throws {
    try job.checkCancellation()
    setMain()
    // AX calls can block while another focus request cancels this job.
    try job.checkCancellation()
    raise()
    try job.checkCancellation()
    activate()
}
