/// Marker of the compiling stub that the package skeleton (PLAN W0.1) leaves in `FabricRichText`.
///
/// It exists so the target builds and its scaffold test links before the owning package lands. The owner
/// deletes this file together with `Tests/FabricRichTextTests/Scaffold.swift` when the first real declaration is added.
package enum FabricRichTextStub {
    /// The name of the module this stub stands in for.
    package nonisolated static let moduleName = "FabricRichText"
}
