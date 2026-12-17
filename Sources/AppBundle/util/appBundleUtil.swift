import AppKit
import Common
import Foundation
import os

let signposter = OSSignposter(subsystem: aeroSpaceAppId, category: .pointsOfInterest)

let myPid = NSRunningApplication.current.processIdentifier
let lockScreenAppBundleId = "com.apple.loginwindow"

func interceptTermination(_ _signal: Int32) {
    signal(_signal, { (signal: Int32) in
        check(Thread.current.isMainThread)
        Task.startUnstructured { @MainActor in
            terminationHandler?.beforeTermination()
            exit(signal)
        }
    } as sig_t)
}

@MainActor
func initTerminationHandler() {
    unsafe _terminationHandler = AppServerTerminationHandler()
}

func centeredWindowOrigin(size: CGSize, in visibleRect: Rect) -> Point {
    Point(x: visibleRect.center.x - size.width / 2, y: visibleRect.center.y - size.height / 2)
}

@MainActor
func windowsToRestoreOnTermination<W: Window>(_ windows: some Sequence<W>) -> [W] {
    // Desktop widgets and other macOS popups should stay in place on quit.
    // Check the popup container directly because windows can be unbound during crash recovery.
    let popups = macosPopupWindowsContainer.allLeafWindowsRecursive.toSet()
    return windows.filter { !popups.contains($0) }
}

/// Each app has one AX worker. After a wait expires, leave the remaining budget for other apps.
/// A completed read with no rect still allows the usual main-monitor fallback.
func restoreWindowsForTermination<W>(
    _ windows: some Sequence<W>,
    until deadline: DispatchTime,
    pid: (W) -> pid_t,
    readRect: (W) -> ResOrTimeout<Rect?>,
    writeFrame: (W, Rect?) -> ResOrTimeout<Void>,
) {
    var timedOutApps: Set<pid_t> = []
    for window in windows {
        if DispatchTime.now() >= deadline { break }
        let app = pid(window)
        if timedOutApps.contains(app) { continue }
        if case .timeout = readRect(window).flatMap({ writeFrame(window, $0) }) {
            timedOutApps.insert(app)
        }
    }
}

private struct AppServerTerminationHandler: TerminationHandler {
    @MainActor
    func beforeTermination() {
        launchPlacement.cancelAll(reason: "shutdown")
        if serverArgs.isReadOnly { return }
        // Bound the total time spent restoring windows, even if many apps are unresponsive.
        let deadline = DispatchTime.now() + .seconds(3)
        restoreWindowsForTermination(
            windowsToRestoreOnTermination(MacWindow.allWindowsMap.values),
            until: deadline,
            pid: { $0.macApp.pid },
            readRect: { $0.platform.getAxRectForTermination(until: deadline) },
        ) { window, rect in
            let monitor = rect?.center.monitorApproximation ?? mainMonitorInfo
            let monitorVisibleRect = monitor.visibleRect
            let windowSize = window.lastFloatingSize ?? CGSize(width: monitorVisibleRect.width, height: monitorVisibleRect.height)
            let point = centeredWindowOrigin(size: windowSize, in: monitorVisibleRect)
            return window.platform.setAxFrameForTermination(point, windowSize, until: deadline)
        }
        // Let saves overlap window restoration. Never extend the shutdown budget
        // or capture the temporary frames used to bring windows back on screen.
        _ = flushPersistedLayout(until: deadline)
        if isDebug {
            let semaphore = DispatchSemaphore(value: 0)
            // Use Task.detached to avoid inheriting @MainActor.
            // If @MainActor was inherited, it would cause a deadlock
            Task.detached {
                await toggleReleaseServerIfDebug(.on)
                semaphore.signal()
            }
            _ = semaphore.wait(timeout: .now() + .seconds(1))
        }
    }
}

@MainActor
func terminateApp() -> Never {
    NSApplication.shared.terminate(nil)
    die("Unreachable code")
}

extension String {
    func copyToClipboard() {
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.string], owner: nil)
        pasteboard.setString(self, forType: .string)
    }
}

func - (a: Point, b: Point) -> Point {
    Point(x: a.x - b.x, y: a.y - b.y)
}

func + (a: Point, b: Point) -> Point {
    Point(x: a.x + b.x, y: a.y + b.y)
}

extension Point {
    func distance(toOuterFrame rect: Rect) -> CGFloat {
        // Subtract 1 from maxX/maxY because the right/bottom bounds are
        // exclusive.
        let dx = max(rect.minX - x, 0, x - (rect.maxX - 1))
        let dy = max(rect.minY - y, 0, y - (rect.maxY - 1))
        return Point(x: dx, y: dy).vectorLength
    }

    func coerce(in rect: Rect) -> Point? {
        guard let xRange = rect.minX.until(incl: rect.maxX - 1) else { return nil }
        guard let yRange = rect.minY.until(incl: rect.maxY - 1) else { return nil }
        return Point(x: x.coerce(in: xRange), y: y.coerce(in: yRange))
    }

    func addingXOffset(_ offset: CGFloat) -> Point { Point(x: x + offset, y: y) }
    func addingYOffset(_ offset: CGFloat) -> Point { Point(x: x, y: y + offset) }
    func addingOffset(_ orientation: Orientation, _ offset: CGFloat) -> Point { orientation == .h ? addingXOffset(offset) : addingYOffset(offset) }

    func getProjection(_ orientation: Orientation) -> Double { orientation == .h ? x : y }

    var vectorLength: CGFloat { sqrt(x * x + y * y) }

    // mainMonitorInfo: every display can be momentarily off during reconfiguration, and it has a placeholder for that
    var monitorApproximation: MonitorInfo { globalUnsortedMonitorInfos.minBy { distance(toOuterFrame: $0.rect) } ?? mainMonitorInfo }
}

extension CGFloat {
    func div(_ denominator: Int) -> CGFloat? {
        denominator == 0 ? nil : self / CGFloat(denominator)
    }

    func coerce(in range: ClosedRange<CGFloat>) -> CGFloat {
        switch true {
            case self > range.upperBound: range.upperBound
            case self < range.lowerBound: range.lowerBound
            default: self
        }
    }
}

#if DEBUG
    let isDebug = true
#else
    let isDebug = false
#endif
