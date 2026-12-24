import AppKit
import Common

enum GlobalObserver {
    private static func onNotif(_ notification: Notification) {
        // Third line of defence against lock screen window. See: closedWindowsCache
        // Second and third lines of defence are technically needed only to avoid potential flickering
        let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
        if app?.bundleIdentifier == lockScreenAppBundleId {
            return
        }
        let notifName = notification.name.rawValue
        let pid = app?.processIdentifier
        Task.startUnstructured { @MainActor in
            if !TrayMenuModel.shared.isEnabled { return }
            if notifName == NSWorkspace.didTerminateApplicationNotification.rawValue ||
                notifName == NSWorkspace.didActivateApplicationNotification.rawValue
            {
                FocusOverlays.shared.windowMayHaveClosed()
            }
            if notifName == NSWorkspace.didActivateApplicationNotification.rawValue {
                scheduleCancellableCompleteRefreshSession(.globalObserver(notifName), earlyLayout: .activation(pid))
            } else {
                scheduleCancellableCompleteRefreshSession(.globalObserver(notifName))
            }
        }
    }

    /// A display can finish reconnecting while locked. macOS can move the windows again on
    /// unlock, even though the target tiles and the monitor geometry haven't changed.
    @MainActor
    static func observeScreenChanges(
        workspace: NotificationCenter, application: NotificationCenter, distributed: NotificationCenter,
        schedule: @escaping @MainActor (String, EarlyLayout) -> Void,
    ) {
        let unlock = Notification.Name("com.apple.screenIsUnlocked")
        var settled: Task<Void, Never>?
        let refresh: @MainActor @Sendable (Notification.Name) -> Void = { name in
            guard TrayMenuModel.shared.isEnabled else { return }
            forgetAppliedWindowFrames()
            // On unlock, position known tiles before waiting for every app to return its windows.
            schedule(name.rawValue, name == unlock ? .always : .none)
            // The Dock, menu bar and windows can settle separately. Share one final pass
            // across a burst of wake, display and unlock notifications.
            settled?.cancel()
            settled = Task.startUnstructured { @MainActor in
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled || !TrayMenuModel.shared.isEnabled { return }
                forgetAppliedWindowFrames()
                schedule(name.rawValue, .none)
            }
        }
        @Sendable func onScreensChanged(_ notification: Notification) {
            let name = notification.name
            Task.startUnstructured { @MainActor in refresh(name) }
        }
        workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main, using: onScreensChanged)
        workspace.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main, using: onScreensChanged)
        application.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: onScreensChanged)
        distributed.addObserver(forName: unlock, object: nil, queue: .main, using: onScreensChanged)
    }

    private static func onHideApp(_ notification: Notification) {
        let notifName = notification.name.rawValue
        Task.startUnstructured { @MainActor in
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            try await runLightSession(.globalObserver(notifName), token) {
                if !serverArgs.isReadOnly && config.automaticallyUnhideMacosHiddenApps {
                    if let w = prevFocus?.windowOrNil,
                       w.macAppUnsafe.nsApp.isHidden,
                       // "Hide others" (cmd-alt-h) -> don't force focus
                       // "Hide app" (cmd-h) -> force focus
                       MacApp.allAppsMap.values.count(where: { $0.nsApp.isHidden }) == 1
                    {
                        // Force focus
                        _ = w.focusWindow()
                        w.nativeFocus()
                    }
                    for app in MacApp.allAppsMap.values {
                        app.nsApp.unhide()
                    }
                }
            }
        }
    }

    /// Whether the last left mouse-down landed on the desktop rather than on a window or the Dock. Read at
    /// mouse-down: by mouse-up a window being minimized may already have animated away from under the cursor
    @MainActor private static var mouseDownWasOnDesktop = false

    /// The app that owns the frontmost window or Dock at the point. nil on the desktop
    @MainActor private static func windowOwner(at point: Point) -> pid_t? {
        let options = CGWindowListOption(arrayLiteral: .optionOnScreenOnly, .excludeDesktopElements)
        guard let infos = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return nil }
        let hit = infos.first { info in
            guard (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value != myPid,
                  ((info[kCGWindowAlpha as String] as? NSNumber)?.doubleValue ?? 1) > 0,
                  let layer = (info[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  (0 ... 20).contains(layer), // Normal, floating, modal panel, Dock. Higher layers are often click-through overlays
                  let boundsDict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict)
            else { return false }
            return bounds.contains(point.asCGPoint)
        }
        return (hit?[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value
    }

    @MainActor
    static func initObserver() {
        let nc = NSWorkspace.shared.notificationCenter
        nc.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didHideApplicationNotification, object: nil, queue: .main, using: onHideApp)
        nc.addObserver(forName: NSWorkspace.didUnhideApplicationNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main, using: onNotif)
        nc.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main, using: onNotif)
        observeScreenChanges(workspace: nc, application: .default, distributed: DistributedNotificationCenter.default()) { name, earlyLayout in
            scheduleCancellableCompleteRefreshSession(.globalObserver(name), earlyLayout: earlyLayout)
        }

        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { @MainActor _ in
            let clicked = windowOwner(at: mouseLocation)
            tabPress = TabPress(pid: NSWorkspace.shared.frontmostApplication?.processIdentifier, clicked: clicked, start: mouseLocation)
            workspaceFocusHold = nil // A click is a request, not fallout of a close
            MouseDragTarget.beginGesture()
            mouseDownWasOnDesktop = clicked == nil
            FocusOverlays.shared.startTracking()
            if FocusMode.shared.stopIfClickedOutside(at: mouseLocation) {
                scheduleCancellableCompleteRefreshSession(.globalObserverLeftMouseDown)
            }
        }

        NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { @MainActor _ in
            tabPress?.release(pid: NSWorkspace.shared.frontmostApplication?.processIdentifier, at: mouseLocation)
            // A drag may have started before AeroSpace was disabled.
            FocusOverlays.shared.stopTracking()
            guard let token: RunSessionGuard = .isServerEnabled else { return }
            let wasOnDesktop = mouseDownWasOnDesktop
            // todo reduce number of refreshSession in the callback
            //  resetManipulatedWithMouseIfPossible might call its own refreshSession
            //  The end of the callback calls refreshSession
            Task.startUnstructured { @MainActor in
                if FocusMode.shared.isActive && !FocusMode.shared.containsFocusedWindow(at: mouseLocation) {
                    FocusMode.shared.stop()
                }
                try await finishMouseManipulation()
                let mouseLocation = mouseLocation
                let clickedMonitor = mouseLocation.monitorApproximation
                switch true {
                    // Detect clicks on desktop of different monitors. Only the desktop: a click on a window or the
                    // Dock activates its app, which may not have updated globalFocus yet (Finder is slow). Focusing the
                    // workspace then raised its most recent window over the clicked one, or un-minimized a window
                    // whose minimize button was clicked
                    case wasOnDesktop &&
                    clickedMonitor.visibleRect.contains(mouseLocation) &&
                    clickedMonitor.visibleWorkspace != globalFocus.workspace &&
                    !FocusMode.shared.containsFocusedWindow(at: mouseLocation):
                        _ = try await runLightSession(.globalObserverLeftMouseUp, token) {
                            clickedMonitor.visibleWorkspace.focusWorkspace()
                        }
                    // Detect close button clicks for unfocused windows. Yes, kAXUIElementDestroyedNotification is that unreliable
                    //  And trigger new window detection that could be delayed due to mouseDown event
                    default:
                        scheduleCancellableCompleteRefreshSession(.globalObserverLeftMouseUp)
                }
            }
        }
    }
}
