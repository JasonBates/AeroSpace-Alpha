import AppKit
import Common

extension Config {
    /// Decide before asking WindowServer. A per-display border can become visible
    /// during a drag, so retain tracking if any configured width can draw.
    var canDrawFocusBorder: Bool {
        guard focusedWindowBorder, focusedWindowBorderOpacity > 0 else { return false }
        switch focusedWindowBorderWidth {
            case .constant(let width): return width > 0
            case .perMonitor(let overrides, let fallback): return fallback > 0 || overrides.contains { $0.value > 0 }
        }
    }
}

/// A transparent, click-through overlay panel that draws a coloured border around the focused window.
/// A native replacement for JankyBorders for the common "highlight the focused window" case.
/// Upstream PR #2107, reworked here for speed: the frame comes from the WindowServer rather than an
/// Accessibility round trip to the app, the border is redrawn the moment AeroSpace's focus changes
/// rather than after the next layout pass, and it follows the pointer at 60 Hz while a mouse button is
/// held, so a dragged or resized window keeps its border.
@MainActor
final class FocusedWindowBorder {
    private var panel: FocusedWindowBorderPanel?
    private let panelCheck = BorderPanelCheck()
    private var owner: WindowServerWindow?
    private var recheck: Task<Void, Never>?

    /// Redraw for the current focus and config. Cheap: one WindowServer query, no AX.
    func refresh(level: NSWindow.Level) {
        guard config.canDrawFocusBorder,
              let window = globalFocus.windowOrNil,
              window.visualWorkspace?.isVisible == true,
              let placement = FocusBorderPlacement(window: window, draggedId: currentlyManipulatedWithMouseWindowId),
              let nativeId = nativeWindowIdForBorder(window),
              let rect = WindowServerWindow(id: nativeId, pid: window.app.pid).frame(),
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
        let current = WindowServerWindow(id: nativeId, pid: window.app.pid)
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
        // AppKit can still report isVisible and accept frame changes after macOS
        // removes the panel from every Space. Rebuild it from the latest focus.
        panelCheck.schedule(isOnScreen: { [weak panel] in
            guard let panel, let id = UInt32(exactly: panel.windowNumber), id != 0 else { return false }
            return WindowServerWindow(id: id, pid: myPid).frame() != nil
        }, recover: { [weak self, weak panel] in
            guard let self, let panel, self.panel === panel, self.owner != nil else { return }
            let level = panel.level
            panel.close()
            self.panel = nil
            self.refresh(level: level)
        })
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
        guard owner != nil else { return }
        panelCheck.cancel()
        recheck?.cancel()
        recheck = nil
        owner = nil
        panel?.orderOut(nil)
    }

    func setLevel(_ level: NSWindow.Level) {
        if let panel, panel.level != level { panel.level = level }
    }
}

/// Let WindowServer commit the panel before checking it. Share one check during
/// a burst of layouts or a drag, then check once more after the last update.
@MainActor
final class BorderPanelCheck {
    private var pending: Task<Void, Never>?
    private var updated = false
    private let delay: Duration

    init(delay: Duration = .milliseconds(400)) {
        self.delay = delay
    }

    @discardableResult
    func schedule(isOnScreen: @escaping () -> Bool, recover: @escaping () -> Void) -> Task<Void, Never> {
        if let pending {
            updated = true
            return pending
        }
        updated = false
        let task = Task.startUnstructured { @MainActor [weak self, delay] in
            repeat {
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled, let self else { return }
                if !isOnScreen() {
                    // Keep the check pending through the redraw so a failed
                    // replacement cannot start an unbounded recreation loop.
                    recover()
                    break
                }
                guard self.updated else { break }
                self.updated = false
            } while true
            self?.pending = nil
        }
        pending = task
        return task
    }

    func cancel() {
        pending?.cancel()
        pending = nil
    }
}

@MainActor
func nativeWindowIdForBorder(_ window: Window) -> UInt32? {
    window.lifeStatus == .alive ? window.nativeWindowId : nil
}
