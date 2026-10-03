/// Marker of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricWork`.
///
/// It exists so the target builds and its scaffold test links before the owning package lands. The owner
/// deletes this file together with `Tests/FabricWorkTests/Scaffold.swift` when the first real declaration is added.
package enum FabricWorkStub {
    /// The name of the module this stub stands in for.
    package nonisolated static let moduleName = "FabricWork"
}
