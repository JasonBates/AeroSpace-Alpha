@testable import AppBundle
import Common
import XCTest

@MainActor
final class NativeWindowIdentityTest: XCTestCase {
    override func setUp() async throws { setUpWorkspacesForTests() }

    private let identity = NativeWindowIdentity()
    private var cancelled: [OpaqueWindowId] = []

    @discardableResult
    private func read(
        _ statuses: [UInt32: WindowLifeStatus], after prior: NativeWindowIdentity.BeforeRead? = nil,
        read: WindowListRead = .complete, pending: Set<UInt32> = [], writes: [OpaqueWindowId] = [], locked: Bool = false,
    ) -> MacAppRefreshResult {
        let fingerprint = AxNativeTabGroupFingerprint(axSubrole: "AXStandardWindow", hasCloseButton: true, hasFullscreenButton: true, hasMinimizeButton: true)
        let snapshot = NativeWindowIdentity.Snapshot(
            statuses: statuses, read: read, fingerprints: statuses.mapValues { _ in fingerprint }, fingerprintPending: pending,
        )
        return identity.reconcile(
            snapshot, after: prior ?? identity.beforeRead, nativeTabs: true, mouseDown: false,
            locked: locked, pendingWrites: writes, cancelFrameWrite: { cancelled.append($0) },
        )
    }

    func testTabSwapCancelsSourceWriteAndOnlyPrunesIfFocusDidNotReturn() throws {
        read([100: .alive])
        let logical = try XCTUnwrap(identity.logicalId(of: 100))
        let window = TestWindow.new(id: logical, parent: globalFocus.workspace.rootTilingContainer)
        identity.recordFocus(200)
        let delayed = read([100: .invisible, 200: .invisible], writes: [logical])
        XCTAssertEqual(delayed.deferredTabSource, 100)
        XCTAssertTrue(delayed.shouldRetry)
        XCTAssertTrue(cancelled.isEmpty)
        let swapped = read([100: .invisible, 200: .alive], writes: [logical])
        XCTAssertEqual(swapped.windows, [logical: .alive])
        XCTAssertEqual(cancelled, [logical])
        XCTAssertEqual(window.nativeGeometryGeneration, 1)
        XCTAssertEqual(identity.nativeId(of: logical), 200)
        XCTAssertNil(identity.logicalId(of: 100))
        let tracked: [UInt32: Int] = [100: 1, 200: 2]
        XCTAssertEqual(identity.beforeRead.retainingWindows(tracked), [200: 2])
        identity.recordFocus(100)
        XCTAssertEqual(identity.beforeRead.retainingWindows(tracked), tracked)
    }

    func testKnownDestinationDoesNotStealAnotherWorkspaceOrCancelItsFrame() throws {
        read([100: .alive, 200: .invisible])
        let source = try XCTUnwrap(identity.logicalId(of: 100))
        let destination = try XCTUnwrap(identity.logicalId(of: 200))
        TestWindow.new(id: source, parent: globalFocus.workspace.rootTilingContainer)
        TestWindow.new(id: destination, parent: Workspace.get(byName: "other").floatingWindowsContainer)
        identity.recordFocus(200)
        XCTAssertNil(identity.beforeRead.pendingFocus)
        let result = read([100: .invisible, 200: .alive], writes: [source, destination])
        XCTAssertEqual(result.windows, [source: .invisible, destination: .alive])
        XCTAssertTrue(cancelled.isEmpty)
    }

    func testStaleListCannotClearNewFocusAndIncompleteListCannotForgetMapping() throws {
        read([100: .alive])
        let logical = try XCTUnwrap(identity.logicalId(of: 100))
        let prior = identity.beforeRead
        identity.recordFocus(200)
        XCTAssertTrue(read([100: .alive], after: prior).shouldRetry)
        XCTAssertEqual(identity.beforeRead.pendingFocus, 200)
        identity.recordFocus(nil)
        read([:], read: .timedOut, writes: [logical])
        XCTAssertEqual(cancelled, [logical])
        XCTAssertEqual(identity.logicalId(of: 100), logical)
        read([:], pending: [100])
        XCTAssertEqual(identity.logicalId(of: 100), logical)
        read([:])
        XCTAssertNil(identity.logicalId(of: 100))
        XCTAssertNil(identity.nativeId(of: logical))
    }

    func testLockDoesNotMergeMatchingWindows() throws {
        read([100: .alive])
        let source = try XCTUnwrap(identity.logicalId(of: 100))
        let result = read([100: .invisible, 200: .alive], writes: [source], locked: true)
        XCTAssertEqual(result.windows.count, 2)
        XCTAssertEqual(identity.nativeId(of: source), 100)
        XCTAssertTrue(cancelled.isEmpty)
    }
}
