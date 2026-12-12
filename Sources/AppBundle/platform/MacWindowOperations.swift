import AppKit
import Common

/// "accepted" is a successful write response. "observed" requires an actual read.
enum WindowOperationOutcome: String, Codable {
    case pending, accepted, rejected, timeout, missing, cancelled, readOnly, observed, dispatched, skipped
}

extension AxResult where T == Void {
    fileprivate var writeOutcome: WindowOperationOutcome {
        if serverArgs.isReadOnly { return .readOnly }
        return switch self {
            case .succ: .accepted
            case .timeout: .timeout
            case .fail: .rejected
        }
    }
}

/// A logical target. Resolve its current native backing at each operation, never at
/// construction. All accessibility work stays on the owning application's worker.
struct MacWindowOperations {
    let app: MacApp
    let windowId: OpaqueWindowId

    func close() {
        let trace = WindowTrace.begin(.close, windowId)
        if serverArgs.isReadOnly { trace?.finish(.readOnly); return }
        app.submitWindowWrite(windowId, .close, trace: trace) { window, _, _ in
            let button = window.getIndividual(Ax.closeButtonAttr)
            if case .timeout = button { return .timeout }
            guard case .succ(let closeButton) = button else { return .missing }
            let status = AXUIElementPerformAction(closeButton.cast, kAXPressAction as CFString)
            return status == .success ? .accepted : AxResult<Void>(status).writeOutcome
        }
    }

    func setNativeFullscreen(_ value: Bool) {
        let trace = WindowTrace.begin(value ? .fullscreen : .exitFullscreen, windowId)
        app.submitWindowWrite(windowId, .frameOrState, trace: trace) { window, _, _ in
            window.setResult(Ax.isFullscreenAttr, value).writeOutcome
        }
    }

    func setNativeMinimized(_ value: Bool) {
        let trace = WindowTrace.begin(value ? .minimize : .unminimize, windowId)
        app.submitWindowWrite(windowId, .frameOrState, trace: trace) { window, _, _ in
            window.setResult(Ax.minimizedAttr, value).writeOutcome
        }
    }

    /// `.succ(nil)` if the attribute can't be read or the window is unknown; `.timeout` if the app didn't answer
    func isMacosNativeFullscreen(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool?> {
        try await app.withWindow(windowId, cm) { window, job in
            window.getIndividual(Ax.isFullscreenAttr).asResOrTimeout
        } ?? .succ(nil)
    }

    /// `.succ(nil)` if the attribute can't be read or the window is unknown; `.timeout` if the app didn't answer
    func isMacosNativeMinimized(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool?> {
        try await app.withWindow(windowId, cm) { window, job in
            window.getIndividual(Ax.minimizedAttr).asResOrTimeout
        } ?? .succ(nil)
    }

    func getMacosWindowNativeState(_ cm: CancellationMode) async throws -> ResOrTimeout<MacosWindowNativeState>? {
        try await app.withWindow(windowId, cm) { window, job in
            let (fullscreenResult, minimizedResult) = window.getMultiple(Ax.isFullscreenAttr, Ax.minimizedAttr)
            guard case .succ(let fullscreen) = fullscreenResult.asResOrTimeout else { return .timeout }
            if fullscreen == true { return .succ(.nativeFullscreen) }
            guard case .succ(let minimized) = minimizedResult.asResOrTimeout else { return .timeout }
            return .succ(minimized == true ? .nativeMinimized : .normal)
        }
    }
}
