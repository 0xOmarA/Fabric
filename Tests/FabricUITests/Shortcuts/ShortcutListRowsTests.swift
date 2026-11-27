import FabricUI
import Testing

/// Help › Keyboard Shortcuts lists what Fabric does, each shortcut once (V3N-12: Slack features Fabric lacks listed as
/// "Unavailable", and React listed with seven keyboard layouts' keys; A143). Each test names the mistake it fails on.
@MainActor
struct ShortcutListRowsTests {
    /// Mistake: a row for an action no Fabric command takes, or a row without its keys as key caps.
    @Test func everyRowIsAnActionFabricTakes() {
        // Arrange
        let bindings = ShortcutBindings()
        let commands = ShortcutRegistry.commands

        // Act
        let rows = ShortcutCatalog.panelRows(bindings: bindings)
        let taken = Set(commands.flatMap(\.slackRows))
        let published = rows.filter { $0.id.hasPrefix("slack.") }.compactMap { Int($0.id.dropFirst("slack.".count)) }

        // Assert
        #expect(published.allSatisfy { taken.contains($0) }, "\(published.filter { !taken.contains($0) })")
        #expect(rows.allSatisfy { $0.available })
        #expect(!rows.contains { $0.title.isEmpty })
        #expect(rows.filter { $0.caps.isEmpty && $0.keys != "Unassigned" && !$0.keys.isEmpty }.isEmpty)
    }

    /// Mistake: another keyboard layout's version of a shortcut listed beside it (⇧⌘¡, ⇧⌘À, ⌘Ö), or dropped from what
    /// the shortcut takes, so a German or Spanish keyboard loses it.
    @Test func eachShortcutShowsOnceAndStillTakesEveryLayout() throws {
        // Arrange
        let bindings = ShortcutBindings()
        let react = try #require(ShortcutRegistry.commands.first { $0.id == "message.react" })
        let help = try #require(ShortcutRegistry.commands.first { $0.id == "window.fabricHelp" })

        // Act
        let rows = ShortcutCatalog.panelRows(bindings: bindings)
        let reactRow = try #require(rows.first { $0.id == "slack.11" })
        let helpRow = try #require(rows.first { $0.id == "slack.98" })

        // Assert
        #expect(reactRow.caps == [["R"], ["⇧", "⌘", "#"]], "\(reactRow.caps)")
        #expect(helpRow.caps == [["⌘", "/"]], "\(helpRow.caps)")
        #expect(!rows.contains { row in ["¡", "À", "、", "Ö", "・"].contains { row.keys.contains($0) } })
        #expect(bindings.keys(for: react).contains(MenuKeyEquivalent("¡", [.command, .shift])))
        #expect(bindings.keys(for: help).contains(MenuKeyEquivalent("ö", [.command])))
    }
}
