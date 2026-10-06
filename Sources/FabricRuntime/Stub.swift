/// Marker of the compiling stub that the package skeleton (PLAN W0.1) left in `FabricRuntime`.
///
/// FabricRuntime is implemented (PLAN W9.1), but the scaffold suites of `FabricIntegrationTests`,
/// `FabricInteropTests` and `FabricSystemTests` still prove their link against this marker; it goes when the
/// packages that own those scaffolds (W10.3, W11.6) replace them.
package enum FabricRuntimeStub {
    /// The name of the module this stub stands in for.
    package nonisolated static let moduleName = "FabricRuntime"
}
