public struct DebugWindowsCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public var health = false
    public var trace: TraceAction? = nil

    public enum TraceAction: String, CaseIterable, Sendable {
        case start, show, stop, clear
    }

    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .debugWindows,
        help: debug_windows_help_generated,
        flags: [
            "--window-id": windowIdSubArgParser(),
            "--health": trueBoolFlag(\.health),
            "--trace": singleValueSubArgParser(\.trace, "<action>") { parseEnum($0, TraceAction.self) },
        ],
        posArgs: [],
        conflictingFlags: [["--health", "--window-id", "--trace"]],
    )
}
