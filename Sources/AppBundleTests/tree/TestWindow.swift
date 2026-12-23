@testable import AppBundle
import AppKit
import Common

final class TestWindow: Window, CustomStringConvertible {
    private var _rect: Rect?
    var nativeWindowIdForTest: UInt32?
    override var nativeWindowId: UInt32? { nativeWindowIdForTest }
    override var onScreenFrame: Rect? { _rect }
    var isMacosFullscreenForTest = false
    var isMacosMinimizedForTest = false
    /// The app doesn't answer when asked whether the window is fullscreen or minimized
    var macosStateReadTimesOutForTest = false
    var setNativeMinimizedCallCountForTest = 0
    var onGetAxSize: (@MainActor () -> Void)?
    var onGetAxRect: (@MainActor () -> Void)?
    var onSetAxFrame: (@MainActor () -> Void)?
    var rejectAxFrameChangesForTest = false
    /// Like a real app, the window refuses to be made smaller than this
    var appMinimumSizeForTest: CGSize?
    var setAxFrameCallCountForTest = 0
    var isHiddenInCornerForTest = false

    @MainActor
    private init(_ id: OpaqueWindowId, _ parent: NonLeafTreeNodeObject, _ adaptiveWeight: CGFloat, _ rect: Rect?, _ app: TestApp) {
        _rect = rect
        super.init(id: id, app, lastFloatingSize: nil, parent: parent, adaptiveWeight: adaptiveWeight, index: INDEX_BIND_LAST)
    }

    @discardableResult
    @MainActor
    static func new(id: OpaqueWindowId, parent: NonLeafTreeNodeObject, adaptiveWeight: CGFloat = 1, rect: Rect? = nil, app: TestApp = .shared) -> TestWindow {
        let wi = TestWindow(id, parent, adaptiveWeight, rect, app)
        app._windows.append(wi)
        return wi
    }

    nonisolated var description: String { "TestWindow(\(windowId))" }

    @MainActor
    override func nativeFocus() {
        appForTests = app
        (app as! TestApp).focusedWindow = self
    }

    override func closeAxWindow() {
        unbindFromParent()
    }

    override func getTitle(_ cm: CancellationMode) async throws -> String { description }

    @MainActor override func getAxRect(_ cm: CancellationMode) async throws -> Rect? { // todo change to not Optional
        // A queued AX reply can describe the native window that existed before a remap during the read.
        let reply = _rect
        onGetAxRect?()
        onGetAxRect = nil
        return reply
    }

    @MainActor override func getAxSize(_ cm: CancellationMode) async throws -> CGSize? {
        let reply = _rect.map { CGSize(width: $0.width, height: $0.height) }
        onGetAxSize?()
        onGetAxSize = nil
        return reply
    }

    private(set) var frameReasons: [WindowFrameReason] = []
    var delayedFrameRejection: FrameRejection?
    var delayFrameRejection = false

    override func writeAxFrame(_ topLeft: Point?, _ size: CGSize?, reason: WindowFrameReason, onRejected: FrameRejection?) {
        // Model the worker's live preflight before counting actual geometry writes.
        if reason.needsFramePreflight, let topLeft {
            let outcome = backgroundFramePreflight(reason: reason, target: topLeft, size: size, readOnly: false, observed: _rect) {
                .res(_rect?.topLeftCorner)
            }
            if outcome == .skipped { return }
        }
        frameReasons.append(reason)
        let callback = onSetAxFrame
        onSetAxFrame = nil
        callback?()
        setAxFrameCallCountForTest += 1
        if rejectAxFrameChangesForTest {
            if delayFrameRejection { delayedFrameRejection = onRejected } else { onRejected?() }
            return
        }
        let current = _rect ?? Rect(topLeftX: 0, topLeftY: 0, width: 0, height: 0)
        _rect = Rect(
            topLeftX: topLeft?.x ?? current.topLeftX,
            topLeftY: topLeft?.y ?? current.topLeftY,
            width: max(size?.width ?? current.width, appMinimumSizeForTest?.width ?? 0),
            height: max(size?.height ?? current.height, appMinimumSizeForTest?.height ?? 0),
        )
    }

    // Like MacWindow, the Bool readers take a timeout for false
    override func isMacosFullscreen(_ cm: CancellationMode) async throws -> Bool { isMacosFullscreenForTest && !macosStateReadTimesOutForTest }
    override func isMacosMinimized(_ cm: CancellationMode) async throws -> Bool { isMacosMinimizedForTest && !macosStateReadTimesOutForTest }
    override func isMacosFullscreenOrTimeout(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        macosStateReadTimesOutForTest ? .timeout : .res(isMacosFullscreenForTest)
    }
    override func isMacosMinimizedOrTimeout(_ cm: CancellationMode) async throws -> ResOrTimeout<Bool> {
        macosStateReadTimesOutForTest ? .timeout : .res(isMacosMinimizedForTest)
    }

    override func setNativeFullscreen(_ value: Bool) {
        isMacosFullscreenForTest = value
    }

    override func setNativeMinimized(_ value: Bool) {
        setNativeMinimizedCallCountForTest += 1
        isMacosMinimizedForTest = value
    }

    override var isHiddenInCorner: Bool { isHiddenInCornerForTest }
}

extension OpaqueWindowId: ExpressibleByIntegerLiteral {
    public init(integerLiteral value: UInt64) { self.init(value) }
}
