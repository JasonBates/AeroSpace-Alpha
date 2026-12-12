import AppKit
import Common
import HotKey
import OrderedCollections

func getDefaultConfigUrlFromProject() -> URL {
    var url = URL(filePath: #filePath)
    check(FileManager.default.fileExists(atPath: url.path))
    while !FileManager.default.fileExists(atPath: url.appending(component: ".git").path) {
        url.deleteLastPathComponent()
    }
    let projectRoot: URL = url
    return projectRoot.appending(component: "docs/config-examples/default-config.toml")
}

var defaultConfigUrl: URL {
    if isUnitTest {
        return getDefaultConfigUrlFromProject()
    } else {
        return Bundle.main.url(forResource: "default-config", withExtension: "toml")
            // Useful for debug builds that are not app bundles
            ?? getDefaultConfigUrlFromProject()
    }
}
@MainActor let defaultConfig: Config = {
    let parsedConfig = parseConfig(Result { try String(contentsOf: defaultConfigUrl, encoding: .utf8) }.getOrDie())
    if !parsedConfig.errors.isEmpty {
        die("Can't parse default config: \(parsedConfig.errors)")
    }
    return parsedConfig.config
}()
@MainActor var config: Config = defaultConfig // todo move to Ctx?
@MainActor var configUrl: URL = defaultConfigUrl

struct Config: Withable {
    var configVersion: ConfigVersion = ._1
    var _afterLoginCommand: [any Command] = []
    var afterStartupCommand: Shell<any Command> = .empty
    var _indentForNestedContainersWithTheSameOrientation: Void = ()
    var enableNormalizationFlattenContainers: Bool = true
    var _nonEmptyWorkspacesRootContainersLayoutOnStartup: Void = ()
    var defaultRootContainerLayout: Layout = .tiles
    var defaultRootContainerOrientation: DefaultContainerOrientation = .auto
    var experimentalNativeTabs: Bool = true
    var startAtLogin: Bool = false
    var autoReloadConfig: Bool = false
    var automaticallyUnhideMacosHiddenApps: Bool = false
    var hiddenWindowsOcclusionCover: Bool = true
    var restoreLayoutOnStartup: Bool = true
    var focusedWindowBorder: Bool = false
    var focusedWindowBorderColor: String = "0xff12B981"
    var focusedWindowBorderWidth: Int = 4
    var focusedWindowBorderOpacity: Int = 100
    var focusedWindowBorderRadius: Int = 10
    var focusedWindowBorderRadiusByApp: [String: Int] = [:]
    var focusedWindowBorderInset: Int = 0
    var accordionPadding: Int = 30
    var minimumWindowHeight: Int = 200
    var enableNormalizationOppositeOrientationForNestedContainers: Bool = true
    var persistentWorkspaces: OrderedSet<String> = []
    var execOnWorkspaceChange: [String] = [] // todo deprecate
    var keyMapping = KeyMapping()
    var execConfig: ExecConfig = ExecConfig()
    var focusFollowsMouse: FocusFollowsMouse = FocusFollowsMouse()

    var onFocusChanged: Shell<any Command> = .empty
    // var onFocusedWorkspaceChanged: [any Command] = []
    var onFocusedMonitorChanged: Shell<any Command> = .empty

    var gaps: Gaps = .zero
    var adaptiveLayout: AdaptiveLayoutConfig = .default
    var singleWindowWidthRules: [SingleWindowWidthRule] = []
    var singleWindowAspectRatio: AspectRatio? = nil
    var singleWindowMinMonitorWidth: Int = 0
    var applyAspectToAccordion: ApplyAspectOrientation = .all
    var workspaceToMonitorForceAssignment: [String: [MonitorDescription]] = [:]
    var modes: [String: Mode] = [:]
    var onWindowDetected: [WindowDetectedCallback] = []
    var onModeChanged: Shell<any Command> = .empty
}

extension Config {
    func borderCornerRadius(appId: String?) -> Int {
        appId.flatMap { focusedWindowBorderRadiusByApp[$0] } ?? focusedWindowBorderRadius
    }
}

struct AdaptiveLayoutConfig: Withable, Equatable, Sendable {
    var enabled: DynamicConfigValue<Bool>
    var oneColumnWidthPercent: Int
    var twoColumnWidthPercent: Int
    var singleRowHeightPercent: Int
    var minimumWindowWidthPercent: Int

    static let `default` = AdaptiveLayoutConfig(
        enabled: .constant(false),
        oneColumnWidthPercent: 33,
        twoColumnWidthPercent: 66,
        singleRowHeightPercent: 90,
        minimumWindowWidthPercent: 60,
    )
}

struct FocusFollowsMouse: Withable {
    var enabled: Bool = false
}

enum ConfigVersion: Int, Comparable, CaseIterable, Sendable, CustomStringConvertible {
    case _1 = 1
    case _2 = 2

    static let max = allCases.max().orDie()
    static let min = allCases.min().orDie()
    static func < (lhs: ConfigVersion, rhs: ConfigVersion) -> Bool { lhs.rawValue < rhs.rawValue }

    var description: String { rawValue.description }
}

enum DefaultContainerOrientation: String {
    case horizontal, vertical, auto
}

struct AspectRatio: Equatable, Sendable {
    let width: CGFloat
    let height: CGFloat
}

struct SingleWindowWidthRule: Equatable, Sendable {
    let minMonitorWidth: Int
    let widthPercent: Int
}

extension Config {
    func singleWindowWidth(monitorWidth: CGFloat, availableWidth: CGFloat, height: CGFloat) -> CGFloat? {
        if let rule = singleWindowWidthRules.last(where: { monitorWidth >= CGFloat($0.minMonitorWidth) }) {
            return availableWidth * CGFloat(rule.widthPercent) / 100
        }
        guard let ratio = singleWindowAspectRatio,
              monitorWidth >= CGFloat(singleWindowMinMonitorWidth) else { return nil }
        return height * ratio.width / ratio.height
    }
}

enum ApplyAspectOrientation: String {
    case vertical, horizontal, all, none

    func matches(_ orientation: Orientation) -> Bool {
        switch self {
            case .all: return true
            case .horizontal: return orientation == .h
            case .vertical: return orientation == .v
            case .none: return false
        }
    }
}
