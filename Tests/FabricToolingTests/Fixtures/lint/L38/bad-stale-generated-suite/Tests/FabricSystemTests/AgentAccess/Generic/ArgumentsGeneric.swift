/// A body file of the generic tests: each function becomes one generated test per provider.
enum ArgumentsGeneric {
    /// One case and era.
    static func malformedArgumentsAreRefused(toolCase: ToolCase, era: MCPClientEra) async throws {
        _ = (toolCase, era)
    }

    /// A function added after the suite was generated: its test is missing from it.
    static func scopeIsEnforced(toolCase: ToolCase, era: MCPClientEra) async throws {
        _ = (toolCase, era)
    }

    /// A helper the generator leaves alone: its parameters are not a case and an era.
    static func helper(name: String) -> String {
        name
    }
}
