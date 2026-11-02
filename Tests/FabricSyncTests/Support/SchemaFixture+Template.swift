import FabricStore
import FabricSync
import FabricTestScratch
import FabricTestStore

/// Fixtures whose store is cloned from the process's template instead of created.
extension SchemaFixture {
    /// A fresh fixture with DC's account-store modules whose store is a clone of the process's template
    /// (`StoreTemplates`): the store `fresh()` creates, with an identity of its own, without running the schema's
    /// creation, `VACUUM` and commits again for every test. Creation itself stays covered by the tests that call
    /// `fresh()` and by `StoreTemplateEquivalenceTests`.
    static func cloned() async throws -> SchemaFixture {
        let fixture = try SchemaFixture(
            rootURL: TestScratch.newFolder(named: "sync"), modules: try AccountSchema.dataCoreModuleSet(), creation: .useExisting)
        _ = try await StoreTemplates.createAccountStore(fixture.store, modules: fixture.modules, creator: .app)
        return fixture
    }
}
