import AppKit
import Common

/// Alternative name: AttrAddressibleStorage
protocol AxUiElementMock {
    func getIndividual<Attr: ReadableAttr>(_ attr: Attr) -> AxResult<Attr.T>
    func getMultiple<each Attr: ReadableAttr>(_ attr: repeat each Attr) -> (repeat AxResult<(each Attr).T>)
    func containingNativeWindowId() -> AxResult<CGWindowID>
}

extension AxUiElementMock {
    // Fixtures implement individual attributes. AXUIElement supplies the native batch operation.
    func getMultiple<each Attr: ReadableAttr>(_ attr: repeat each Attr) -> (repeat AxResult<(each Attr).T>) {
        (repeat getIndividual(each attr))
    }

    var cast: AXUIElement { self as! AXUIElement }

    /// For callers to whom a timed out read and a missing attribute mean the same. See ``getIndividual(_:)``
    func get<Attr: ReadableAttr>(_ attr: Attr) -> Attr.T? { getIndividual(attr).valueOrNil }
}
