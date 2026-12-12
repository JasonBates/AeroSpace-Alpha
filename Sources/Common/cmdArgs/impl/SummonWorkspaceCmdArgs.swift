public struct SummonWorkspaceCmdArgs: CmdArgs {
    /*conforms*/ public var commonState: CmdArgsCommonState
    public init(rawArgs: StrArrSlice) { self.commonState = .init(rawArgs) }
    public static let parser: CmdParser<Self> = .init(
        kind: .summonWorkspace,
        help: summon_workspace_help_generated,
        flags: [
            "--when-visible": singleValueSubArgParser(\.whenVisible, "<action>") { parseEnum($0, WhenVisible.self) },
            "--fail-if-noop": trueBoolFlag(\.failIfNoop),
        ],
        posArgs: [
            doubleDashArg(mandatory: false),
            newMandatoryPosArgParser(\.target, parseWorkspaceName, placeholder: "<workspace>"),
        ],
    )

    public var target: Lateinit<WorkspaceName> = .uninitialized
    public var failIfNoop: Bool = false
    public var whenVisible: WhenVisible? = nil

    public enum WhenVisible: String, CaseIterable, Sendable {
        case move, focus, swap
    }
}

private func parseWorkspaceName(i: PosArgParserInput) -> ParsedCliArgs<WorkspaceName> {
    .init(WorkspaceName.parse(i.arg), advanceBy: 1)
}
