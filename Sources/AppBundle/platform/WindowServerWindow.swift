import AppKit

/// WindowServer can retain cached bounds after a close. Only trust an on-screen
/// window with the expected owner, both for the border and for frame checks.
struct WindowServerWindow: Equatable, Sendable {
    let id: UInt32
    let pid: pid_t

    func frame() -> Rect? {
        let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(id)) as? [[String: Any]]
        return frame(from: rows?.first)
    }

    func frame(from info: [String: Any]?) -> Rect? {
        guard let info,
              info[kCGWindowNumber as String] as? UInt32 == id,
              info[kCGWindowOwnerPID as String] as? pid_t == pid,
              info[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = info[kCGWindowBounds as String] as? [String: Any],
              let x = bounds["X"] as? CGFloat, let y = bounds["Y"] as? CGFloat,
              let width = bounds["Width"] as? CGFloat, let height = bounds["Height"] as? CGFloat,
              width > 0, height > 0 else { return nil }
        return Rect(topLeftX: x, topLeftY: y, width: width, height: height)
    }
}
