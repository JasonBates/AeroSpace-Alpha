import Common
import Foundation
import os

enum WindowFrameReason: String, Codable {
    case direct, tile, retry, floating, fullscreen, focusMode, restore, monitorMove, hide, repark, reveal, move, resize, center
}

/// Local opt-in journal. Only fixed labels, logical IDs and geometry cross this boundary.
/// Never format an AX notification, command arguments, window title or application identity.
enum WindowTrace {
    static let capacity = 256

    enum Operation: String, Codable {
        case keepWorkspace, ignoreParkedFocus
        case frame, readFrame, focus, nativeFocus, close, minimize, unminimize, fullscreen, exitFullscreen
    }

    struct Geometry: Codable, Equatable {
        let x: CGFloat?
        let y: CGFloat?
        let width: CGFloat?
        let height: CGFloat?

        init(_ origin: Point?, _ size: CGSize?) {
            x = origin?.x.finiteValue
            y = origin?.y.finiteValue
            width = size?.width.finiteValue
            height = size?.height.finiteValue
        }
    }

    struct Event: Codable {
        let sequence: Int
        let elapsedMs: UInt64
        let source: String
        let operation: Operation
        let windowId: OpaqueWindowId?
        let fromWindowId: OpaqueWindowId?
        let reason: WindowFrameReason?
        let requested: Geometry?
        var observed: Geometry?
        var outcome: WindowOperationOutcome
    }

    struct Snapshot: Codable {
        let recording: Bool
        let dropped: Int
        let events: [Event]
    }

    /// AX replies can arrive after stop, a new recording or reuse of the same ring slot.
    /// Update the original event only. The receipt does not keep an app or window alive.
    struct Receipt: Sendable {
        fileprivate let epoch: UInt64
        fileprivate let sequence: Int

        func finish(_ outcome: WindowOperationOutcome, observed: Geometry? = nil) {
            storage.withLock { state in
                let slot = (sequence - 1) % capacity
                guard state.recording, state.epoch == epoch, state.events[slot].sequence == sequence,
                      state.events[slot].outcome == .pending else { return }
                state.events[slot].observed = observed
                state.events[slot].outcome = outcome
            }
        }
    }

    private struct Storage {
        var epoch: UInt64 = 0
        var recording = false
        var started: UInt64 = 0
        var count = 0
        var events: [Event] = []
    }

    // AX workers and the main actor share a single ring. No AX call or encoding runs under this lock.
    private static let storage = OSAllocatedUnfairLock(initialState: Storage())

    static func start() {
        storage.withLock { state in
            state = Storage(epoch: state.epoch &+ 1, recording: true, started: DispatchTime.now().uptimeNanoseconds)
        }
    }

    static func clear() {
        storage.withLock { state in state = Storage(epoch: state.epoch &+ 1) }
    }

    static func stop() {
        storage.withLock { $0.recording = false }
    }

    static func snapshot() -> Snapshot {
        storage.withLock { state in
            let split = state.events.count == capacity ? state.count % capacity : 0
            return Snapshot(
                recording: state.recording,
                dropped: state.count - state.events.count,
                events: Array(state.events[split...] + state.events[..<split]),
            )
        }
    }

    static func focusChanged(from previous: OpaqueWindowId?, to next: OpaqueWindowId?) {
        guard previous != next else { return }
        _ = begin(.focus, next, from: previous, outcome: .observed)
    }

    static func begin(
        _ operation: Operation, _ windowId: OpaqueWindowId?,
        from previous: OpaqueWindowId? = nil, reason: WindowFrameReason? = nil,
        requested: Geometry? = nil, outcome: WindowOperationOutcome = .pending,
    ) -> Receipt? {
        storage.withLock { state in
            guard state.recording else { return nil }
            let slot = state.count % capacity
            state.count += 1
            let event = Event(
                sequence: state.count, elapsedMs: (DispatchTime.now().uptimeNanoseconds - state.started) / 1_000_000,
                source: source, operation: operation, windowId: windowId, fromWindowId: previous, reason: reason,
                requested: requested, outcome: outcome,
            )
            if state.events.count < capacity {
                state.events.append(event)
            } else {
                state.events[slot] = event
            }
            return Receipt(epoch: state.epoch, sequence: event.sequence)
        }
    }

    private static var source: String {
        switch refreshSessionEvent {
            case .socketServer(let args): type(of: args).info.kind.rawValue
            case .ax("frameWriteRejected"): "frameWriteRejected"
            case .ax("windowsEnumerationRetry"): "windowsEnumerationRetry"
            case .ax: "accessibility"
            case .globalObserver: "system"
            case .globalObserverLeftMouseDown: "mouseDown"
            case .globalObserverLeftMouseUp: "mouseUp"
            case .focusFollowsMouse: "focusFollowsMouse"
            case .hotkeyBinding: "hotkey"
            case .configAutoReload: "configReload"
            case .menuBarButton: "menuBar"
            case .resetManipulatedWithMouse: "mouseReset"
            case .observedMinimumSizeChanged: "minimumSize"
            case .startup: "startup"
            case nil: "internal"
        }
    }
}

extension CGFloat {
    fileprivate var finiteValue: CGFloat? { isFinite ? self : nil }
}
