enum DeltaTool: QueryTool {
    struct Input {
        static let name: ToolName = "delta_input"
    }

    static let name: ToolName = "delta_tool"
}

enum EpsilonTool: CommandTool {
    static let title: StaticString = "Epsilon"
}

extension EpsilonTool {
    static let name: ToolName = "epsilon_tool"
}
