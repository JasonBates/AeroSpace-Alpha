@testable import AppBundle
import Common
import XCTest

final class NativeFocusPolicyTest: XCTestCase {
    private let start = Date(timeIntervalSince1970: 100)

    func testOnlyAdoptedReadingsEstablishTheSourceOfAWindowSwitch() {
        var policy = NativeFocusPolicy()
        policy.acknowledge(1)
        XCTAssertEqual(policy.lastAdoptedWindowId, 1)
        policy.acknowledge(2, adopted: false)
        XCTAssertNil(policy.lastAdoptedWindowId)
        XCTAssertEqual(policy.observe(2, currentWorkspace: nil, nativeWorkspace: nil, aeroSpaceIsFrontmost: false, now: start), .unchanged)
        policy.acknowledge(1)
        policy.invalidateReading()
        XCTAssertNil(policy.lastAdoptedWindowId)
    }

    func testHoldSuppressesRepeatedFocusUntilExactExpiry() {
        var policy = NativeFocusPolicy()
        policy.hold = WorkspaceFocusHold(workspaceName: "work", since: start)
        func sample(_ seconds: Double) -> NativeFocusPolicy.Action {
            policy.observe(1, currentWorkspace: "work", nativeWorkspace: "other", aeroSpaceIsFrontmost: false, now: start.addingTimeInterval(seconds))
        }
        XCTAssertEqual(sample(0), .keepWorkspace)
        XCTAssertNil(policy.lastAdoptedWindowId)
        XCTAssertEqual(sample(0.999), .unchanged)
        XCTAssertEqual(sample(1), .considerAdoption)
        XCTAssertNil(policy.hold)
        XCTAssertEqual(sample(1.1), .considerAdoption, "An unacknowledged observation must be retried")
        policy.acknowledge(1)
        XCTAssertEqual(sample(1.2), .unchanged)
        policy.invalidateReading()
        XCTAssertEqual(sample(1.3), .considerAdoption)
    }

    func testEmptyWorkspaceSettlesOnlyWhenAeroSpaceTakesFocus() {
        var policy = NativeFocusPolicy()
        policy.hold = WorkspaceFocusHold(workspaceName: "work", since: start)
        _ = policy.observe(nil, currentWorkspace: "work", nativeWorkspace: nil, aeroSpaceIsFrontmost: false, now: start)
        policy.acknowledge(nil)
        XCTAssertNotNil(policy.hold)
        let parked = policy.observe(5, currentWorkspace: "work", nativeWorkspace: "other", aeroSpaceIsFrontmost: false, now: start)
        XCTAssertEqual(parked, .keepWorkspace)
        _ = policy.observe(nil, currentWorkspace: "work", nativeWorkspace: nil, aeroSpaceIsFrontmost: true, now: start)
        XCTAssertNil(policy.hold)
    }

    func testEmptyReadingCanSettleAfterAeroSpaceBecomesFrontmost() {
        var policy = NativeFocusPolicy()
        policy.hold = WorkspaceFocusHold(workspaceName: "work", since: start)
        _ = policy.observe(nil, currentWorkspace: "work", nativeWorkspace: nil, aeroSpaceIsFrontmost: false, now: start)
        policy.acknowledge(nil)
        let sameWindow = policy.observe(nil, currentWorkspace: "work", nativeWorkspace: nil, aeroSpaceIsFrontmost: true, now: start)
        XCTAssertEqual(sameWindow, .unchanged)
        XCTAssertNil(policy.hold)
        let next = policy.observe(2, currentWorkspace: "work", nativeWorkspace: "other", aeroSpaceIsFrontmost: false, now: start)
        XCTAssertEqual(next, .considerAdoption)
    }

    func testReturningToAWindowOnTheHeldWorkspaceReleasesTheNextSwitch() {
        var policy = NativeFocusPolicy()
        policy.hold = WorkspaceFocusHold(workspaceName: "work", since: start)
        _ = policy.observe(1, currentWorkspace: "work", nativeWorkspace: "work", aeroSpaceIsFrontmost: false, now: start)
        policy.acknowledge(1)
        XCTAssertNil(policy.hold)
        let next = policy.observe(2, currentWorkspace: "work", nativeWorkspace: "other", aeroSpaceIsFrontmost: false, now: start)
        XCTAssertEqual(next, .considerAdoption)
    }
}
