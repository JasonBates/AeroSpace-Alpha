import AppKit
import Common

/// The one ordering policy for focus overlays. The backdrop comes to the front on
/// every layout, so a visible border needs its own level until Focus Mode ends.
@MainActor
final class FocusOverlays {
    static let shared = FocusOverlays()
    static let backdropLevel = NSWindow.Level.floating

    static func borderLevel(inFocusMode: Bool) -> NSWindow.Level {
        inFocusMode ? NSWindow.Level(rawValue: backdropLevel.rawValue + 1) : .floating
    }

    enum Update: Equatable {
        case showBackdrop(Rect)
        case hideBackdrop
        case refreshBorder(NSWindow.Level)
        case resetBorderLevel(NSWindow.Level)
        case validateOwner
        case hideBorder
    }

    private let render: (Update) -> Void
    private var trackingTimer: Timer?
    private var trackingGeneration = 0
    private var showingBackdrop = false
    private var borderRaised = false

    private convenience init() {
        let border = FocusedWindowBorder()
        let dimmer = FocusDimmer(level: Self.backdropLevel)
        self.init { update in
            guard !isUnitTest else { return }
            switch update {
                case .showBackdrop(let frame): dimmer.show(around: frame)
                case .hideBackdrop: dimmer.hide()
                case .refreshBorder(let level): border.refresh(level: level)
                case .resetBorderLevel(let level): border.setLevel(level)
                case .validateOwner: border.validateOwner()
                case .hideBorder: border.hide()
            }
        }
    }

    init(render: @escaping (Update) -> Void) {
        self.render = render
    }

    /// Only validate the current border. The next layout still owns focus and dimming.
    func windowMayHaveClosed() {
        render(.validateOwner)
    }

    func refreshAfterLayout() {
        guard TrayMenuModel.shared.isEnabled else { return hide() }
        if let frame = FocusMode.shared.activeFrame {
            showingBackdrop = true
            render(.showBackdrop(frame))
        } else {
            hideBackdropPanel()
        }
        refreshBorder()
    }

    /// Focus and pointer changes should never restart a backdrop animation.
    func refreshBorder() {
        guard TrayMenuModel.shared.isEnabled else { return hide() }
        borderRaised = FocusMode.shared.isActive
        render(.refreshBorder(Self.borderLevel(inFocusMode: borderRaised)))
    }

    /// A focus change can raise the border before the first layout shows the backdrop.
    func hideBackdrop() {
        hideBackdropPanel()
        if borderRaised {
            borderRaised = false
            render(.resetBorderLevel(Self.borderLevel(inFocusMode: false)))
        }
    }

    private func hideBackdropPanel() {
        guard showingBackdrop else { return }
        showingBackdrop = false
        render(.hideBackdrop)
    }

    func hide() {
        cancelTracking()
        hideBackdrop()
        render(.hideBorder)
    }

    /// AX movement notifications are too sparse for drags. Only the border follows
    /// the WindowServer at 60 Hz. A queued callback must not outlive its gesture.
    func startTracking() {
        guard !isUnitTest, TrayMenuModel.shared.isEnabled, config.focusedWindowBorder, trackingTimer == nil else { return }
        let generation = trackingGeneration
        trackingTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] _ in
            Task.startUnstructured { @MainActor in
                guard let self, self.trackingGeneration == generation else { return }
                self.refreshBorder()
            }
        }
    }

    func stopTracking() {
        cancelTracking()
        refreshBorder()
    }

    private func cancelTracking() {
        trackingGeneration += 1
        trackingTimer?.invalidate()
        trackingTimer = nil
    }
}
