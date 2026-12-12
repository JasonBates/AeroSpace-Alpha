@testable import AppBundle
import XCTest

final class AppControlPermissionTest: XCTestCase {
    func testAppProtectionOverrideStartsWithMacOS273() {
        for (major, minor, expected) in [(26, 6, false), (27, 2, false), (27, 3, true), (27, 4, true), (28, 0, true)] {
            let os = OperatingSystemVersion(majorVersion: major, minorVersion: minor, patchVersion: 1)
            XCTAssertEqual(usesAppProtectionOverride(os), expected)
        }
    }
}
