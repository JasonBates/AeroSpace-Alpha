@testable import AppBundle
import Testing
import XCTest

final class ProcessGoneTest: XCTestCase {
    func testRunningProcessIsNotGone() {
        XCTAssertFalse(isProcessGone(getpid()))
        XCTAssertFalse(isProcessGone(1)) // launchd: owned by root, kill answers EPERM
    }

    func testExitedProcessIsGone() throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
        try process.run()
        let pid = process.processIdentifier
        process.waitUntilExit()
        XCTAssertTrue(isProcessGone(pid))
    }

    func testInvalidPidIsNotReportedGone() {
        XCTAssertFalse(isProcessGone(-1))
        XCTAssertFalse(isProcessGone(0))
    }
}
