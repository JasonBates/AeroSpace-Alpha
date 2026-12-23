import AppKit
import Common

/// Reads the native focused window and adopts it (see updateFocusCache).
///
/// The read asks the frontmost app over AX, and an app that is losing focus can take ~100 ms to answer. If macOS
/// made another app frontmost meanwhile, a later session has usually adopted that app's window already, and this
/// stale answer would pull focus back to the app the user just left: the focus border flicks back to it, and stays
/// there if no later session corrects it. So the answer is dropped when the frontmost app changed during the read.
@MainActor func syncFocusFromMacOs(_ cm: CancellationMode, forActivation: Bool = false) async throws -> (window: Window, wasVisible: Bool)? {
    let frontmostPidBefore = NSWorkspace.shared.frontmostApplication?.processIdentifier
    let reading = try await getNativeFocusedWindow(cm)
    let frontmostPidAfter = NSWorkspace.shared.frontmostApplication?.processIdentifier
    if isNativeFocusReadingStale(frontmostPidBefore: frontmostPidBefore, frontmostPidAfter: frontmostPidAfter) { return nil }
    // The app didn't answer in time. Taken as "no focused window", it would make the next good reading of the same
    // window look like a focus change, and that would be adopted (AX timeout series, upstream 2a0035f5)
    guard case .res(let nativeFocused) = reading else { return nil }
    if let nativeFocused { try await debugWindowsIfRecording(nativeFocused, cm) }
    // Updating focus can itself make a previously hidden workspace visible.
    let wasVisible = forActivation && nativeFocused?.nodeWorkspace?.isVisible == true
    updateFocusCache(nativeFocused, forActivation: forActivation)
    return nativeFocused.map { ($0, wasVisible) }
}

func isNativeFocusReadingStale(frontmostPidBefore: pid_t?, frontmostPidAfter: pid_t?) -> Bool {
    frontmostPidBefore != frontmostPidAfter
}
