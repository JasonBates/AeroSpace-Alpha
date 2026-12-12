import AppKit
import Common

/// Alternative name: AttrAddressibleStorage
protocol AxUiElementMock {
    /// Upstream calls it `getIndividual`. Upstream's `getIndividual(attr).valueOrNil` is this fork's `get(attr)`
    func getResult<Attr: ReadableAttr>(_ attr: Attr) -> AxResult<Attr.T>
    func containingNativeWindowId() -> AxResult<CGWindowID>
}

extension AxUiElementMock {
    var cast: AXUIElement { self as! AXUIElement }

    /// For callers to whom a timed out read and a missing attribute mean the same. See ``getResult(_:)``
    func get<Attr: ReadableAttr>(_ attr: Attr) -> Attr.T? { getResult(attr).valueOrNil }
}
