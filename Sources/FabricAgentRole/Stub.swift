/// Marker of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricAgentRole`.
///
/// It exists so the target builds and its scaffold test links before the owning package lands. The owner
/// deletes this file together with `Tests/FabricAgentRoleTests/Scaffold.swift` and replaces `AgentRole` below.
package enum FabricAgentRoleStub {
    /// The name of the module this stub stands in for.
    package nonisolated static let moduleName = "FabricAgentRole"
}

/// Placeholder for the headless role entry point (PN), present only so `Sources/Fabric/main.swift` compiles.
package enum AgentRole {
    /// Runs the headless role; the stub returns at once.
    package static func run() {}
}
