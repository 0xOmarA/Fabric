/// Marker of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricCore`.
///
/// It exists so the target builds and its scaffold test links before the owning package lands. The owner
/// deletes this file together with `Tests/FabricCoreTests/Scaffold.swift` when the first real declaration is
/// added, and replaces `LaunchRole` below with the canonical type of BB 1.4.1.
package enum FabricCoreStub {
    /// The name of the module this stub stands in for.
    package nonisolated static let moduleName = "FabricCore"
}

/// Placeholder for the role type of BB 1.4.1, present only so `Sources/Fabric/main.swift` compiles.
///
/// W0.2 replaces it with the validated parser; this version selects the agent for exactly the agent argument
/// and refuses nothing.
package enum LaunchRole: Sendable, Hashable {
    /// The app role.
    case app
    /// The headless agent role.
    case agent

    /// The one argument that selects the agent role.
    package static let agentArgument = "--fabric-role=agent"

    /// Chooses the role from the process arguments, ignoring the executable path at index 0.
    package static func select(_ arguments: [String]) -> LaunchRole {
        arguments.dropFirst().contains(agentArgument) ? .agent : .app
    }
}
