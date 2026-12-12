@testable import AppBundle
import Testing
import XCTest

/// AX timeout series (upstream 2a0035f5): window registration and popup revalidation wait for an answer instead
/// of deciding on a timed out read
@MainActor
final class WindowRegistrationTimeoutTest: XCTestCase {
    func testTimedOutWindowTypeDefersRegistrationWithoutFurtherReads() async throws {
        var reads: [String] = []
        let result = try await read(hasLaunchRequest: true, windowType: .timeout, isMinimized: .succ(false), isFullscreen: .succ(false), log: &reads)
        assertEquals(result, .timeout)
        assertEquals(reads, ["type"])
    }

    func testWithoutALaunchRequestOnlyTheWindowTypeIsRead() async throws {
        var reads: [String] = []
        let result = try await read(hasLaunchRequest: false, windowType: .succ(.dialog), isMinimized: .timeout, isFullscreen: .timeout, log: &reads)
        assertEquals(result, .succ(InitialWindowRegistrationReads(windowType: .dialog, isMinimized: nil, isFullscreen: nil)))
        assertEquals(reads, ["type"])
    }

    /// A timed out state read made the launched window ineligible, and it was registered on the fallback workspace
    func testTimedOutStateOfALaunchedWindowDefersRegistration() async throws {
        var reads: [String] = []
        assertEquals(try await read(hasLaunchRequest: true, windowType: .succ(.window), isMinimized: .timeout, isFullscreen: .succ(false), log: &reads), .timeout)
        assertEquals(reads, ["type", "minimized"])
        reads = []
        assertEquals(try await read(hasLaunchRequest: true, windowType: .succ(.window), isMinimized: .succ(false), isFullscreen: .timeout, log: &reads), .timeout)
        assertEquals(reads, ["type", "minimized", "fullscreen"])
    }

    func testLaunchedWindowIsRegisteredWithItsStates() async throws {
        var reads: [String] = []
        let result = try await read(hasLaunchRequest: true, windowType: .succ(.window), isMinimized: .succ(false), isFullscreen: .succ(nil), log: &reads)
        // An unreadable attribute is an answer: the launch placement then declines, as before the series
        assertEquals(result, .succ(InitialWindowRegistrationReads(windowType: .window, isMinimized: false, isFullscreen: nil)))
    }

    func testPopupIsPromotedOnlyOnADefiniteAnswer() {
        assertEquals(popupRevalidation(isWindow: .succ(true)), .promote)
        assertEquals(popupRevalidation(isWindow: .succ(false)), .keep)
        assertEquals(popupRevalidation(isWindow: .timeout), .keepAndRetry)
    }

    private func read(
        hasLaunchRequest: Bool,
        windowType: ResOrTimeout<AxUiElementWindowType>,
        isMinimized: ResOrTimeout<Bool?>,
        isFullscreen: ResOrTimeout<Bool?>,
        log: inout [String],
    ) async throws -> ResOrTimeout<InitialWindowRegistrationReads> {
        var reads: [String] = []
        defer { log = reads }
        return try await readForInitialWindowRegistration(
            hasLaunchRequest: hasLaunchRequest,
            windowType: { reads.append("type"); return windowType },
            isMinimized: { reads.append("minimized"); return isMinimized },
            isFullscreen: { reads.append("fullscreen"); return isFullscreen },
        )
    }
}
