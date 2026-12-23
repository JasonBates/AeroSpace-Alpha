import AppKit
import Common

extension MacWindowOperations {
    func getAxSize(_ cm: CancellationMode) async throws -> CGSize? {
        try await app.withWindow(windowId, cm) { window, _ in
            window.get(Ax.sizeAttr)
        }
    }

    func getAxRect(_ cm: CancellationMode) async throws -> Rect? {
        let trace = WindowTrace.begin(.readFrame, windowId)
        do {
            let result = try await app.withWindow(windowId, cm) { window, job in
                try readFrame(window, job)
            }
            guard let result else {
                trace?.finish(.missing)
                return nil
            }
            trace?.finish(result.outcome, observed: result.rect.map { .init($0.topLeftCorner, $0.size) })
            return result.rect
        } catch {
            trace?.finish(.cancelled)
            throw error
        }
    }

    func setAxFrame(
        _ topLeft: Point?, _ size: CGSize?, reason: WindowFrameReason,
        observedMinimumSize: ObservedMinimumSize,
        nativeGeometryGeneration: Int,
        onRejected: FrameRejection?,
    ) {
        let trace = WindowTrace.begin(.frame, windowId, reason: reason, requested: .init(topLeft, size))
        let reject: @Sendable () -> Void = {
            guard let onRejected else { return }
            Task.startUnstructured { @MainActor in
                try await Task.sleep(for: .milliseconds(150))
                onRejected()
            }
        }
        // Resolve the same native identity as submitWindowWrite before crossing
        // to the app worker. Always enqueue so this supersedes older frame jobs.
        let owner = reason.needsFramePreflight
            ? app.nativeWindowId(of: windowId).map { WindowServerWindow(id: $0, pid: app.pid) }
            : nil
        app.submitWindowWrite(windowId, .frameOrState, trace: trace, onMissing: reject) { [windowId] window, axApp, job in
            if let owner, let topLeft {
                let observed = serverArgs.isReadOnly ? nil : owner.frame()
                try job.checkCancellation()
                let outcome = backgroundFramePreflight(
                    reason: reason, target: topLeft, size: size, readOnly: serverArgs.isReadOnly, observed: observed,
                ) {
                    window.getIndividual(Ax.topLeftCornerAttr)
                }
                try job.checkCancellation()
                if let outcome {
                    trace?.finish(outcome, observed: observed.map { .init($0.topLeftCorner, $0.size) })
                    return outcome
                }
            }
            let (outcome, sizeWrites) = try disableAnimations(app: axApp, job) {
                try setFrame(window, topLeft, size, job)
            }
            try job.checkCancellation()
            if outcome != .accepted { reject() }
            // A position failure still allows size learning. A refused size can leave the old
            // frame in place, so require evidence of shrinkage before treating it as a minimum.
            guard let size, !serverArgs.isReadOnly, canLearnMinimumSize(afterSizeWrites: sizeWrites),
                  let observed = window.get(Ax.sizeAttr) else { return outcome }
            // Reuse the existing read. A successful AX write alone does not prove the resulting frame.
            trace?.finish(outcome, observed: .init(nil, observed))
            let refusedAt = sizeWrites.last?.valueOrNil == nil ? observed : nil
            guard refusedAt != nil || observedMinimumSize.updated(requested: size, observed: observed) != observedMinimumSize else { return outcome }
            Task.startUnstructured { @MainActor in
                guard !job.isCancelled, let current = Window.get(byId: windowId),
                      current.nativeGeometryGeneration == nativeGeometryGeneration else { return }
                try await current.confirmObservedMinimumSize(requested: size, refusedAt: refusedAt)
            }
            return outcome
        }
    }

    func setAxFrameForTermination(_ topLeft: Point?, _ size: CGSize?, until deadline: DispatchTime) -> ResOrTimeout<Void> {
        app.cancelFrameWrite(windowId)
        return app.withWindowForTermination(windowId, until: deadline) { window, axApp, job -> Void? in
            _ = try disableAnimations(app: axApp, job) {
                try setFrame(window, topLeft, size, job)
            }
            return ()
        }.map { _ in () }
    }

    func getAxRectForTermination(until deadline: DispatchTime) -> ResOrTimeout<Rect?> {
        app.withWindowForTermination(windowId, until: deadline) { window, _, job in
            try readFrame(window, job).rect
        }
    }
}

extension WindowFrameReason {
    var needsFramePreflight: Bool { self == .repark || self == .fullscreen || self == .focusMode }
}

/// A nil result proceeds with the write. Check the current frame on every
/// refresh so a rejected request or an external move can be corrected.
func backgroundFramePreflight(
    reason: WindowFrameReason, target: Point, size: CGSize?, readOnly: Bool,
    observed: Rect?, readPosition: () -> ResOrTimeout<Point?>,
) -> WindowOperationOutcome? {
    if readOnly { return .readOnly }
    if reason == .focusMode, let observed, let size {
        // Percentage-based Focus Mode bounds can land between screen points.
        guard abs(observed.topLeftX - target.x) < 1, abs(observed.topLeftY - target.y) < 1,
              abs(observed.width - size.width) < 1, abs(observed.height - size.height) < 1 else { return nil }
        return .skipped
    }
    if reason == .fullscreen, let size {
        return observed?.topLeftCorner == target && observed?.size == size ? .skipped : nil
    }
    guard reason == .repark, size == nil else { return nil }
    // WindowServer may omit fully off-screen windows. Fall back to the
    // original AX position check in that case.
    let reading = observed.map { ResOrTimeout<Point?>.res($0.topLeftCorner) } ?? readPosition()
    guard case .res(let position) = reading else { return .timeout }
    // macOS can pull the title bar upward. Require the exact horizontal
    // position and keep the whole exposed column inside the corner strip.
    guard let position, position.x == target.x, position.y <= target.y,
          position.y >= target.y + 1 - hideCornerCoverHeight else { return nil }
    return .skipped
}

private func readFrame(_ window: AXUIElement, _ job: RunLoopJob) throws -> (rect: Rect?, outcome: WindowOperationOutcome) {
    try job.checkCancellation()
    let (position, dimensions) = window.getMultiple(Ax.topLeftCornerAttr, Ax.sizeAttr, stopOnError: true)
    if case .timeout = position { return (nil, .timeout) }
    if case .timeout = dimensions { return (nil, .timeout) }
    guard let point = position.valueOrNil(), let size = dimensions.valueOrNil() else { return (nil, .missing) }
    return (Rect(topLeftX: point.x, topLeftY: point.y, width: size.width, height: size.height), .observed)
}

/// The last size write and the position determine whether to retry. Both sizes matter for learning.
func frameWriteOutcome(position: AxResult<Void>?, sizeWrites: [AxResult<Void>]) -> WindowOperationOutcome {
    if case .timeout = position { return .timeout }
    if case .timeout = sizeWrites.last { return .timeout }
    if case .fail = position { return .rejected }
    if case .fail = sizeWrites.last { return .rejected }
    return .accepted
}

private func setFrame(
    _ window: AXUIElement, _ topLeft: Point?, _ size: CGSize?, _ job: RunLoopJob,
) throws -> (WindowOperationOutcome, [AxResult<Void>]) {
    var sizeWrites: [AxResult<Void>] = []
    // Set size and then the position. The order is important https://github.com/nikitabobko/AeroSpace/issues/143
    //                                                        https://github.com/nikitabobko/AeroSpace/issues/335
    if let size { sizeWrites.append(window.setResult(Ax.sizeAttr, size)) }
    try job.checkCancellation()
    let moved = topLeft.map { window.setResult(Ax.topLeftCornerAttr, $0) }
    try job.checkCancellation()
    if topLeft != nil, let size { sizeWrites.append(window.setResult(Ax.sizeAttr, size)) }
    let outcome: WindowOperationOutcome = serverArgs.isReadOnly ? .readOnly : frameWriteOutcome(position: moved, sizeWrites: sizeWrites)
    return (outcome, sizeWrites)
}

// Some undocumented magic
// References: https://github.com/koekeishiya/yabai/commit/3fe4c77b001e1a4f613c26f01ea68c0f09327f3a
//             https://github.com/rxhanson/Rectangle/pull/285
private func disableAnimations<T>(app: AXUIElement, _ job: RunLoopJob, _ body: () throws -> T) throws -> T {
    let wasEnabled = app.get(Ax.enhancedUserInterfaceAttr) == true
    if wasEnabled {
        app.set(Ax.enhancedUserInterfaceAttr, false)
    }
    defer {
        if wasEnabled {
            app.set(Ax.enhancedUserInterfaceAttr, true)
        }
    }
    try job.checkCancellation()
    return try body()
}
