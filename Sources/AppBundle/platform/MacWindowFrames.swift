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
        app.submitWindowWrite(windowId, .frameOrState, trace: trace, onMissing: reject) { [windowId] window, axApp, job in
            if reason == .repark, let topLeft, size == nil {
                let outcome = parkingWritePreflight(target: topLeft, readOnly: serverArgs.isReadOnly) {
                    window.getIndividual(Ax.topLeftCornerAttr)
                }
                try job.checkCancellation()
                if let outcome { return outcome }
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

/// Check on the app worker before touching animation settings. A previous parking request
/// may have failed, or the app may have moved itself back on screen. A nil result proceeds
/// with the write, including when an app cannot report its position.
func parkingWritePreflight(target: Point, readOnly: Bool, readPosition: () -> ResOrTimeout<Point?>) -> WindowOperationOutcome? {
    if readOnly { return .readOnly }
    guard case .res(let position) = readPosition() else { return .timeout }
    return position == target ? .skipped : nil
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
