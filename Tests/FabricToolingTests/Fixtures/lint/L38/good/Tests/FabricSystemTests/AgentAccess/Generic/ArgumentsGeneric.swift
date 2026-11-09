/// A body file of the generic tests: each function becomes one generated test per provider.
enum ArgumentsGeneric {
    /// One case and era.
    static func malformedArgumentsAreRefused(toolCase: ToolCase, era: MCPClientEra) async throws {
        _ = (toolCase, era)
    }

    /// A helper the generator leaves alone: its parameters are not a case and an era.
    static func helper(name: String) -> String {
        name
    }
}
