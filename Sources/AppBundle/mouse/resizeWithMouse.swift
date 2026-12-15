import AppKit
import Common

func resizedObs(_: AXObserver, ax: AXUIElement, notif: CFString, _: UnsafeMutableRawPointer?) {
    let notif = notif as String
    let nativeWindowId = ax.containingNativeWindowId().valueOrNil()
    let pid = axTaskLocalAppThreadToken.orDie().pid
    Task.startUnstructured { @MainActor in
        guard let token: RunSessionGuard = .isServerEnabled else { return }
        guard let nativeWindowId,
              let window = Window.get(byNativeId: nativeWindowId, pid: pid),
              let target = try await mouseDragTarget(window)
        else {
            scheduleCancellableCompleteRefreshSession(.ax(notif))
            return
        }
        MouseResizeSession.schedule {
            try checkCancellation(.cancellable)
            try await runLightSession(.ax(notif), token) {
                try await resizeWithMouse(window, target: target)
            }
        }
    }
}

@MainActor
func resizeWithMouse(_ window: Window, target: MouseDragTarget? = nil) async throws {
    let target = target ?? MouseDragTarget(window)
    guard target.canApply(window, buttonDown: isUnitTest || isLeftMouseButtonDown) else { return }
    resetClosedWindowsCache()
    guard MouseResizeSession.workspace(for: window) != nil else { return }
    let rect = try await window.getAxRect(.cancellable)
    guard target.canApply(window, buttonDown: isUnitTest || isLeftMouseButtonDown), let rect,
          let workspace = MouseResizeSession.workspace(for: window) else { return }
    for correction in MouseResizeSession.corrections(for: window, observed: rect, in: workspace) {
        window.setAxFrame(correction.topLeftCorner, correction.size, reason: .resize)
    }
}
