import FabricUI
import Testing

/// The registered shortcuts have unique identities and compatible defaults.
@MainActor
@Suite
struct ShortcutRegistryConsistencyTests {
    /// Every command has a unique ID, and no pair of overlapping defaults shares a key.
    @Test
    func registryHasUniqueIDsAndNonoverlappingDefaults() {
        let commands = ShortcutRegistry.commands
        let clashes = ShortcutRegistry.conflicts(in: commands)

        #expect(Set(commands.map(\.id)).count == commands.count)
        let rows = ShortcutCatalog.panelRows(bindings: ShortcutBindings())
        #expect(Set(rows.map(\.id)).count == rows.count)
        #expect(clashes.isEmpty, "Conflicting defaults: \(clashes)")
    }
}
