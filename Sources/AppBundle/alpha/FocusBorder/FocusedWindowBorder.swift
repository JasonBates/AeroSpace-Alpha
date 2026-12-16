import AppKit
import Common

/// A transparent, click-through overlay panel that draws a coloured border around the focused window.
/// A native replacement for JankyBorders for the common "highlight the focused window" case.
/// Upstream PR #2107, reworked here for speed: the frame comes from the WindowServer rather than an
/// Accessibility round trip to the app, the border is redrawn the moment AeroSpace's focus changes
/// rather than after the next layout pass, and it follows the pointer at 60 Hz while a mouse button is
/// held, so a dragged or resized window keeps its border.
@MainActor
final class FocusedWindowBorder {
    private var panel: FocusedWindowBorderPanel?
    private var owner: BorderOwner?
    private var recheck: Task<Void, Never>?

    /// Redraw for the current focus and config. Cheap: one WindowServer query, no AX.
    func refresh(level: NSWindow.Level) {
        guard config.focusedWindowBorder,
              let window = globalFocus.windowOrNil,
              window.visualWorkspace?.isVisible == true,
              let placement = FocusBorderPlacement(window: window, draggedId: currentlyManipulatedWithMouseWindowId),
              let nativeId = nativeWindowIdForBorder(window),
              let rect = BorderOwner(id: nativeId, pid: window.app.pid).frame(),
              placement.accepts(rect)
        else {
            hide()
            return
        }
        // A dragged window can cross screens before AeroSpace moves its workspace.
        let frame = rect.overlayFrame(mainDisplayHeight: mainMonitorInfo.height)
        let width: Int
        let screen: NSScreen?
        switch config.focusedWindowBorderWidth {
            case .constant(let value):
                width = value
                let center = CGPoint(x: frame.midX, y: frame.midY)
                screen = NSScreen.screens.first { $0.frame.contains(center) }
            case .perMonitor:
                let monitor = rect.center.monitorApproximation
                width = config.focusedWindowBorderWidth.getValue(for: monitor)
                screen = NSScreen.screens.getOrNil(atIndex: monitor.monitorAppKitNsScreenScreensId - 1)
        }
        guard width > 0 else { return hide() }
        let current = BorderOwner(id: nativeId, pid: window.app.pid)
        if owner != current {
            recheck?.cancel()
            owner = current
        }
        let panel = panel ?? FocusedWindowBorderPanel()
        self.panel = panel
        panel.show(
            around: frame,
            style: FocusedWindowBorderStyle(
                colorHex: config.focusedWindowBorderColor,
                width: width,
                opacityPercent: config.focusedWindowBorderOpacity,
                cornerRadius: config.borderCornerRadius(appId: window.app.rawAppBundleId),
                inset: config.focusedWindowBorderInset,
            ),
            level: level,
            scale: screen?.backingScaleFactor ?? 1,
        )
    }

    /// WindowServer may drop a window just before or just after the AX notification.
    /// Retire only the outline we actually drew. Never wait for another app's AX reads.
    func validateOwner() {
        guard let owner else { return }
        guard owner.frame() != nil else { return hide() }
        recheck?.cancel()
        recheck = Task.startUnstructured { @MainActor [weak self] in
            for delay in [20, 60, 120] {
                try? await Task.sleep(for: .milliseconds(delay))
                guard !Task.isCancelled, let self, self.owner == owner else { return }
                if owner.frame() == nil { return self.hide() }
            }
        }
    }

    func hide() {
        recheck?.cancel()
        recheck = nil
        owner = nil
        panel?.orderOut(nil)
    }

    func setLevel(_ level: NSWindow.Level) {
        if let panel, panel.level != level { panel.level = level }
    }
}

@MainActor
func nativeWindowIdForBorder(_ window: Window) -> UInt32? {
    window.lifeStatus == .alive ? window.nativeWindowId : nil
}

/// A closed window can still have cached bounds. Require the live owner and
/// on-screen flag both when drawing and when checking a potential closure.
struct BorderOwner: Equatable {
    let id: UInt32
    let pid: pid_t

    func frame() -> Rect? {
        let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]]
        return frame(from: rows?.first)
    }

    func frame(from info: [String: Any]?) -> Rect? {
        guard let info,
              info[kCGWindowNumber as String] as? UInt32 == id,
              info[kCGWindowOwnerPID as String] as? pid_t == pid,
              info[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let x = bounds["X"] as? CGFloat, let y = bounds["Y"] as? CGFloat,
              let width = bounds["Width"] as? CGFloat, let height = bounds["Height"] as? CGFloat,
              width > 0, height > 0 else { return nil }
        return Rect(topLeftX: x, topLeftY: y, width: width, height: height)
    }
}
