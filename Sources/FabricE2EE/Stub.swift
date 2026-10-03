/// Marker of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricE2EE`.
///
/// It exists so the target builds and its scaffold test links before the owning package lands. The owner
/// deletes this file together with `Tests/FabricE2EETests/Scaffold.swift` when the first real declaration is added.
package enum FabricE2EEStub {
    /// The name of the module this stub stands in for.
    package nonisolated static let moduleName = "FabricE2EE"
}
