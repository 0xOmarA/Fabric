/// Marker of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricAppRole`.
///
/// It exists so the target builds and its scaffold test links before the owning package lands. The owner
/// deletes this file together with `Tests/FabricAppRoleTests/Scaffold.swift` and replaces `AppRole` below.
package enum FabricAppRoleStub {
    /// The name of the module this stub stands in for.
    package nonisolated static let moduleName = "FabricAppRole"
}

/// Placeholder for the app role entry point (ES), present only so `Sources/Fabric/main.swift` compiles.
package enum AppRole {
    /// Runs the app role; the stub returns at once.
    package static func run() {}
}
