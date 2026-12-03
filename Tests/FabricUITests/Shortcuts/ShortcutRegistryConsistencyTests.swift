import FabricUI
import Testing

/// The registered shortcuts have unique identities and compatible defaults.
@MainActor
@Suite
struct ShortcutRegistryConsistencyTests {
    /// Every command has a unique ID, and no pair of overlapping defaults shares a key.
    @Test
    func registryHasUniqueIDsAndNonoverlappingDefaults() {
        // Arrange
        let commands = ShortcutRegistry.commands
        let sourceRows = SlackShortcutCensus.rows
        // Act
        let commandIDs = Set(commands.map(\.id))
        let sourceIDs = Set(sourceRows.map(\.id))
        let answered = Set(commands.flatMap(\.slackRows))
        let unavailable = sourceRows.filter { [.noFeature, .reserved].contains($0.answer) }.map(\.id)
        let clashes = ShortcutRegistry.conflicts(in: commands)
        // Assert
        #expect(commandIDs.count == commands.count)
        #expect(sourceIDs.count == sourceRows.count)
        #expect(sourceIDs == Set(1...126))
        #expect(answered.subtracting(sourceIDs).isEmpty)
        #expect(answered.intersection(unavailable).isEmpty)
        let missing = sourceIDs.subtracting(unavailable).subtracting(answered).sorted()
        #expect(missing.isEmpty, "Supported Slack rows without a command: \(missing)")
        #expect(clashes.isEmpty, "Conflicting defaults: \(clashes)")
    }
}
