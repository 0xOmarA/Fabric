import FabricAppRole
import FabricStore
import FabricUI
import Testing

/// The UI files' module sets create on a fresh file, each module's statements in their written order (the other sets:
/// `EveryModuleSetCreatesTests` in FabricRuntimeTests).
struct UIModuleSetsCreateTests {
    /// `ui.sqlite`'s set and the drafts' own set create every module at its current version. Fails if a UI module lists
    /// a statement before one it depends on.
    @Test func uiSetsCreateTheirModulesInWrittenOrder() throws {
        // Arrange
        let sets = [("ui state", try UIStateFile.modules), ("drafts", try SchemaModuleSet.uiDrafts)]

        // Act
        let created = try sets.map { name, set in (name, set.moduleIDs, try set.createOnAFreshFile().map(\.module)) }

        // Assert
        for (name, expected, records) in created {
            #expect(Set(records) == Set(expected) && records.count == expected.count, "\(name): \(records)")
        }
    }
}
