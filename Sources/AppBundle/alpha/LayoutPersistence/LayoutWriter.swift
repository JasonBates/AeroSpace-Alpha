import Common
import Foundation
import os

/// One active write and at most one newer snapshot. The worker never needs
/// the main actor, even while termination waits for it to finish.
final class LayoutWriter: Sendable {
    private static let logger = Logger(subsystem: aeroSpaceAppId, category: "layout-save")

    struct FailureLogLimiter {
        private var nextReport: ContinuousClock.Instant?

        mutating func shouldReport(at now: ContinuousClock.Instant) -> Bool {
            if let nextReport, now < nextReport { return false }
            nextReport = now.advanced(by: .seconds(60))
            return true
        }
    }

    private struct Request: Equatable, Sendable {
        let layout: PersistedLayout
        let url: URL
    }

    private struct State {
        var lastSaved: Request?
        var pending: Request?
        var running = false
        var failureLog = FailureLogLimiter()
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let queue = DispatchQueue(label: "aerospace.layout.save", qos: .utility)
    private let writes = DispatchGroup()
    private let write: @Sendable (PersistedLayout, URL) throws -> Void

    init(write: @escaping @Sendable (PersistedLayout, URL) throws -> Void = LayoutWriter.writeFile) {
        self.write = write
    }

    func submit(_ layout: PersistedLayout, to url: URL) {
        let request = Request(layout: layout, url: url)
        state.withLock { state in
            if state.running {
                // Even a return to the last saved layout can supersede an in-flight change.
                state.pending = request
                return
            }
            guard request != state.lastSaved else { return }
            state.pending = request
            state.running = true
            queue.async(group: writes) { self.drain() }
        }
    }

    private func next() -> Request? {
        state.withLock { state in
            let request = state.pending
            state.pending = nil
            guard let request, request != state.lastSaved else {
                state.running = false
                return nil
            }
            return request
        }
    }

    private func drain() {
        while let request = next() {
            do {
                try write(request.layout, request.url)
                state.withLock { $0.lastSaved = request }
            } catch {
                // Keep the last successful snapshot. A later refresh can retry
                // this layout or supply a newer one without waiting for the disk.
                if state.withLock({ $0.failureLog.shouldReport(at: .now) }) {
                    // Descriptions can include the user's path or window data.
                    let failure = error as NSError
                    Self.logger.error("Could not save layout (\(failure.domain, privacy: .public) \(failure.code))")
                }
            }
        }
    }

    func flush(until deadline: DispatchTime) -> Bool {
        writes.wait(timeout: deadline) == .success
    }

    private static func writeFile(_ layout: PersistedLayout, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(layout)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
    }
}
