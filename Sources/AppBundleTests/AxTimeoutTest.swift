@testable import AppBundle
import AppKit
import Common
import Testing
import XCTest

/// AX timeout series (upstream 613ce915, 2a0035f5): a read that timed out must leave the decision open
/// (`.timeout`), never turn into a different answer that would then stick
final class AxTimeoutTest: XCTestCase {
    /// For every recorded window and every attribute the heuristics read, time that one read out. The heuristics
    /// must either give the answer they give without the timeout, or report the timeout. Never another answer
    func testTimeoutOfAnySingleReadNeverChangesTheVerdictOfRecordedWindows() throws {
        var dumps = 0
        var timeouts = 0
        try forEachAxDump(projectRoot.appending(path: "./axDumps")) { file, window, app, bundleId, activationPolicy, windowLevel in
            dumps += 1
            let expectedType = window.getWindowType(axApp: app, bundleId, activationPolicy, windowLevel)
            let expectedIsDialog = window.isDialogHeuristic(bundleId, windowLevel)
            let expectedIsWindow = window.isWindowHeuristic(axApp: app, bundleId, activationPolicy, windowLevel)
            for key in heuristicReadKeys {
                let timingOutWindow = TimingOutAxElement(base: window, timedOutKey: key)
                let timingOutApp = TimingOutAxElement(base: app, timedOutKey: key)
                let type = timingOutWindow.getWindowType(axApp: timingOutApp, bundleId, activationPolicy, windowLevel)
                let isDialog = timingOutWindow.isDialogHeuristic(bundleId, windowLevel)
                let isWindow = timingOutWindow.isWindowHeuristic(axApp: timingOutApp, bundleId, activationPolicy, windowLevel)
                let message = "\(file.lastPathComponent), \(key) timed out"
                XCTAssertTrue(type == .timeout || type == expectedType, "\(message): \(type) instead of \(expectedType)")
                XCTAssertTrue(isDialog == .timeout || isDialog == expectedIsDialog, "\(message): isDialog \(isDialog)")
                XCTAssertTrue(isWindow == .timeout || isWindow == expectedIsWindow, "\(message): isWindow \(isWindow)")
                if type == .timeout { timeouts += 1 }
            }
        }
        XCTAssertGreaterThan(dumps, 100)
        XCTAssertGreaterThan(timeouts, dumps) // The timeouts were really seen, at least the subrole read of each window
    }

    /// Before the series, a timed out AXSubrole read made a normal window a dialog, floated for good
    func testStandardWindowWhoseSubroleReadTimesOutIsNotTakenForDialog() {
        var window = standardWindow()
        assertEquals(window.isDialogHeuristic(nil, .normalWindow), .res(false))
        assertEquals(window.getWindowType(axApp: app(focusing: window), nil, .regular, .normalWindow), .res(.window))

        window.timedOut = [Ax.subroleAttr.key]
        assertEquals(window.isDialogHeuristic(nil, .normalWindow), .timeout)
        assertEquals(window.getWindowType(axApp: app(focusing: window), nil, .regular, .normalWindow), .timeout)
    }

    /// The enabled state is read from the button element, a second AX element the recorded dumps can't time out
    func testTimedOutEnabledReadOfFullscreenButtonIsNotTakenForDialog() {
        var window = standardWindow()
        window.values[Ax.fullscreenButtonAttr.key] = FakeAxElement(values: [Ax.enabledAttr.key: true], timedOut: [Ax.enabledAttr.key])
        assertEquals(window.isDialogHeuristic(nil, .normalWindow), .timeout)

        // Ghostty decides on the enabled state of two buttons
        window.values[Ax.closeButtonAttr.key] = FakeAxElement(values: [Ax.enabledAttr.key: true])
        assertEquals(window.isDialogHeuristic(.ghostty, .normalWindow), .timeout)
        window.values[Ax.fullscreenButtonAttr.key] = FakeAxElement(values: [Ax.enabledAttr.key: true])
        assertEquals(window.isDialogHeuristic(.ghostty, .normalWindow), .res(false))
    }

    /// Upstream ee90359d (AX timeout 5/n): the native tab fingerprint is read once and kept, so it must be complete
    func testNativeTabFingerprintIsNotTakenFromATimedOutRead() {
        let window = standardWindow()
        assertEquals(
            axNativeTabGroupFingerprint(of: window),
            .res(AxNativeTabGroupFingerprint(axSubrole: kAXStandardWindowSubrole, hasCloseButton: true, hasFullscreenButton: true, hasMinimizeButton: true)),
        )
        for key in [Ax.subroleAttr.key, Ax.closeButtonAttr.key, Ax.fullscreenButtonAttr.key, Ax.minimizeButtonAttr.key] {
            var timingOut = window
            timingOut.timedOut = [key]
            assertEquals(axNativeTabGroupFingerprint(of: timingOut), .timeout, additionalMsg: key)
        }
        // Missing attributes are a real answer: an overlay without buttons
        assertEquals(
            axNativeTabGroupFingerprint(of: FakeAxElement()),
            .res(AxNativeTabGroupFingerprint(axSubrole: "", hasCloseButton: false, hasFullscreenButton: false, hasMinimizeButton: false)),
        )
    }

    func testMissingSubroleDoesNotHideLaterButtonTimeout() {
        let window = FakeAxElement(timedOut: [Ax.minimizeButtonAttr.key])
        assertEquals(axNativeTabGroupFingerprint(of: window), .timeout)
    }

    /// The window list and the focused window are decoded by reading the window id of each element. A timeout
    /// there must not turn into "not a window": the list would look complete without that window
    func testWindowListWithATimedOutElementIsIncompleteNotShorter() {
        let ids: [String: ResOrTimeout<CGWindowID?>] = ["a": .res(1), "desktop": .res(nil), "slow": .timeout, "b": .res(2)]
        let windowId: (String) -> ResOrTimeout<CGWindowID?> = { ids[$0]! }
        assertEquals(decodeAxWindowList(["a", "desktop", "b"], windowId: windowId).valueOrNilIfTimeout?.map(\.windowId), [1, 2])
        XCTAssertNil(decodeAxWindowList(["a", "slow", "b"], windowId: windowId).valueOrNilIfTimeout)
        XCTAssertNil(decodeAxWindowList(["slow"], windowId: windowId).valueOrNilIfTimeout)
    }

    func testFocusedElementWhoseWindowIdTimedOutIsNotNoFocusedWindow() {
        assertEquals(decodeAxWindow("a", windowId: { _ in .res(7) }).valueOrNilIfTimeout??.windowId, 7)
        XCTAssertTrue(decodeAxWindow("desktop", windowId: { _ in .res(nil) }).valueOrNilIfTimeout.map { $0 == nil } == true)
        XCTAssertTrue(decodeAxWindow("slow", windowId: { _ in .timeout }).valueOrNilIfTimeout == nil)
    }

    func testTimeoutOfTheDecoderIsATimeoutOfTheRead() {
        assertEquals(ResOrTimeout<ResOrTimeout<Int>?>.res(.res(1)).flattened().valueOrNil(), 1)
        assertEquals(ResOrTimeout<ResOrTimeout<Int>?>.res(.timeout).flattened(), .timeout)
        assertEquals(ResOrTimeout<ResOrTimeout<Int>?>.timeout.flattened(), .timeout)
        assertEquals(ResOrTimeout<ResOrTimeout<Int>?>.res(nil).flattened(), .res(nil))
    }

    func testMissingAttributeIsAnAnswerButTimeoutIsNot() {
        assertEquals(ResOrTimeout<Int?>.res(1).valueOrNil(), 1)
        assertEquals(ResOrTimeout<Int?>(.noValue), .res(nil))
        assertEquals(ResOrTimeout<Int?>(.cannotComplete), .timeout)
        assertEquals(ResOrTimeout<Int?>.timeout.valueOrNil(), nil)
    }

    func testOrAndAndShortCircuitAndKeepTimeouts() {
        let unreachable: () -> ResOrTimeout<Bool> = { XCTFail("Must not be evaluated"); return .timeout }
        assertEquals(ResOrTimeout.res(true).or(unreachable), .res(true))
        assertEquals(ResOrTimeout.res(false).and(unreachable), .res(false))
        assertEquals(ResOrTimeout<Bool>.timeout.or(unreachable), .timeout)
        assertEquals(ResOrTimeout<Bool>.timeout.and(unreachable), .timeout)
        assertEquals(ResOrTimeout.res(false).or { .timeout }, .timeout)
        assertEquals(ResOrTimeout.res(true).and { .res(false) }, .res(false))
    }
}

/// Every attribute the window type heuristics read, plus the native window id
private let heuristicReadKeys: [String] = [
    Ax.subroleAttr.key, Ax.titleAttr.key, Ax.identifierAttr.key,
    Ax.closeButtonAttr.key, Ax.fullscreenButtonAttr.key, Ax.zoomButtonAttr.key, Ax.minimizeButtonAttr.key,
    Ax.isFocused.key, Ax.isMainAttr.key, Ax.focusedWindowAttr.key,
    containingNativeWindowIdKey,
]
private let containingNativeWindowIdKey = "Aero.containingNativeWindowId"

/// A recorded element that times out on one attribute
private struct TimingOutAxElement: AxUiElementMock {
    let base: [String: Json]
    let timedOutKey: String

    func getIndividual<Attr: ReadableAttr>(_ attr: Attr) -> ResOrTimeout<Attr.T?> {
        attr.key == timedOutKey ? .timeout : base.getIndividual(attr)
    }

    func containingNativeWindowId() -> ResOrTimeout<CGWindowID?> {
        timedOutKey == containingNativeWindowIdKey ? .timeout : base.containingNativeWindowId()
    }
}

/// A hand-built element. `values` holds the decoded attribute values (Attr.T), buttons included
private struct FakeAxElement: AxUiElementMock {
    var values: [String: Any] = [:]
    var timedOut: Set<String> = []
    var windowId: CGWindowID = 1

    func getIndividual<Attr: ReadableAttr>(_ attr: Attr) -> ResOrTimeout<Attr.T?> {
        if timedOut.contains(attr.key) { return .timeout }
        guard let value = values[attr.key] else { return .res(nil) }
        return .res((value as! Attr.T))
    }

    func containingNativeWindowId() -> ResOrTimeout<CGWindowID?> {
        timedOut.contains(containingNativeWindowIdKey) ? .timeout : .res(windowId)
    }
}

private func standardWindow() -> FakeAxElement {
    let enabledButton = FakeAxElement(values: [Ax.enabledAttr.key: true])
    return FakeAxElement(values: [
        Ax.subroleAttr.key: kAXStandardWindowSubrole,
        Ax.titleAttr.key: "Document",
        Ax.closeButtonAttr.key: enabledButton,
        Ax.fullscreenButtonAttr.key: enabledButton,
        Ax.zoomButtonAttr.key: enabledButton,
        Ax.minimizeButtonAttr.key: enabledButton,
        Ax.isFocused.key: true,
        Ax.isMainAttr.key: true,
    ])
}

private func app(focusing window: FakeAxElement) -> FakeAxElement {
    FakeAxElement(values: [Ax.focusedWindowAttr.key: (windowId: window.windowId, ax: window as AxUiElementMock)])
}

private func forEachAxDump(
    _ dir: URL,
    _ body: (URL, [String: Json], [String: Json], KnownBundleId?, NSApplication.ActivationPolicy, MacOsWindowLevel?) throws -> Void,
) throws {
    for file in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) {
        if file.isDirectory {
            try forEachAxDump(file, body)
            continue
        }
        if file.pathExtension == "md" { continue }
        let rawJson = try JSONSerialization.jsonObject(with: Data(contentsOf: file), options: [.json5Allowed]) as! [String: Any]
        let json = Json.newOrDieRecursive(rawJson).asDictOrDie
        try body(
            file,
            json,
            json["Aero.AXApp"]!.asDictOrDie,
            (rawJson["Aero.App.appBundleId"] as? String).flatMap { KnownBundleId(rawValue: $0) },
            .from(string: rawJson["Aero.App.nsApp.activationPolicy"] as! String),
            json["Aero.windowLevel"].map { MacOsWindowLevel.fromJson($0) ?? dieT() },
        )
    }
}
