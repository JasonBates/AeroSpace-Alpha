import AppKit
import Common

@MainActor private var recovery = LayoutRecovery()

private var persistedLayoutUrl: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first.orDie()
        .appending(path: aeroSpaceAppId)
        .appending(path: "layout.json")
}

@MainActor private var isLayoutPersistenceOn: Bool {
    config.restoreLayoutOnStartup && !isUnitTest && !serverArgs.isReadOnly
}

/// Call before the first refresh, so that windows detected by it are recognised
@MainActor func loadPersistedLayoutAtStartup() {
    if isLayoutPersistenceOn { loadPersistedLayout(from: persistedLayoutUrl) }
}

/// A missing, unreadable or older-format file is the same as no saved layout
@MainActor func loadPersistedLayout(from url: URL) {
    guard let data = try? Data(contentsOf: url),
          let layout = try? JSONDecoder().decode(PersistedLayout.self, from: data),
          layout.version == PersistedLayout.currentVersion
    else {
        recovery = LayoutRecovery()
        return
    }
    recovery = LayoutRecovery(layout)
}

/// After the initial enumeration and before the first layout, place surviving windows.
/// Enable saving even on a cold start with no layout file.
@MainActor func restorePersistedLayoutAtStartup() async -> Bool {
    let windows = MacWindow.allWindows
    var restored: Set<PersistedWindowIdentity> = []
    if let layout = recovery.beginRestore() {
        restored = (try? await applyPersistedLayout(layout, to: windows)) ?? []
    }
    let announcements = recovery.finishRestore(restored)
    for window in windows where announcements.contains(window.windowId) {
        announceDetectedWindow(window)
    }
    return !restored.isEmpty
}

/// A window that existed before the restart skips the new-window rules.
@MainActor func restorePersistedPlacementIfNeeded(newlyDetectedWindow window: Window) async throws -> Bool {
    let action = recovery.detect(
        window.windowId,
        identity: persistedIdentity(of: window),
        canPlaceLate: window.parent is TilingContainer || window.parent is FloatingWindowsContainer,
    )
    switch action {
        case .newWindow: return false
        case .awaitingRestore: return true
        case .late(let placement):
            window.restoreWindowState(placement)
            try await window.restorePlacement(placement)
            announceDetectedWindow(window)
            return true
    }
}

/// Call when a refresh has finished
@MainActor func savePersistedLayoutIfChanged() {
    guard isLayoutPersistenceOn else { return }
    // Behind the lock screen every window looks closed
    if NSWorkspace.shared.frontmostApplication?.bundleIdentifier == lockScreenAppBundleId { return }
    savePersistedLayoutIfChanged(to: persistedLayoutUrl)
}

@MainActor func savePersistedLayoutIfChanged(to url: URL) {
    do {
        try recovery.saveIfChanged(capturePersistedLayout()) { layout in
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let data = try encoder.encode(layout)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        }
    } catch {
        // Keep the previous good file and retry on a subsequent completed refresh.
    }
}

@MainActor func resetPersistedLayoutStateForTests(pending layout: PersistedLayout? = nil) {
    recovery = LayoutRecovery(layout)
    if layout != nil { _ = recovery.beginRestore() }
}
