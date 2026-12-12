import FabricUI
import Foundation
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
        #expect(reactRow.caps == [["R"], ["⌘", "Shift", "#"]], "\(reactRow.caps)")
        #expect(helpRow.caps == [["⌘", "/"]], "\(helpRow.caps)")
        #expect(!rows.contains { row in ["¡", "À", "、", "Ö", "・"].contains { row.keys.contains($0) } })
        #expect(bindings.keys(for: react).contains(MenuKeyEquivalent("¡", [.command, .shift])))
        #expect(bindings.keys(for: help).contains(MenuKeyEquivalent("ö", [.command])))
    }

    /// Users can type what the key caps say. Searching one command listed in two sections returns it once.
    @Test func searchAcceptsKeyNamesAndReturnsEachCommandOnce() {
        let rows = ShortcutCatalog.panelRows(bindings: ShortcutBindings())
        let option = ShortcutHelpView.rows(matching: "Option", in: rows)
        let chord = ShortcutHelpView.rows(matching: "cmd shift #", in: rows)
        let react = ShortcutHelpView.rows(matching: "React", in: rows)
        #expect(option.contains { $0.title == "Find in Conversation" })
        #expect(chord.contains { $0.title == "React" })
        #expect(react.count(where: { $0.title == "React" }) == 1)
    }

    /// Mistake: the panel's search field narrowing nothing, matching only the title's case, or dropping a section's
    /// matching rows; an empty field lists every row.
    @Test func theSearchNarrowsRowsByTitleWhateverTheCase() {
        // Arrange
        let rows = ShortcutCatalog.panelRows(bindings: ShortcutBindings())

        // Act
        let all = ShortcutHelpView.rows(matching: "", in: rows)
        let threads = ShortcutHelpView.rows(matching: "THREAD", in: rows)
        let none = ShortcutHelpView.rows(matching: "zzzz-no-such-shortcut", in: rows)

        // Assert
        #expect(all == rows)
        #expect(!threads.isEmpty && threads.count < rows.count)
        #expect(threads.allSatisfy { $0.title.localizedCaseInsensitiveContains("thread") || $0.keys.localizedCaseInsensitiveContains("thread") })
        #expect(threads == rows.filter { $0.title.localizedCaseInsensitiveContains("thread") || $0.keys.localizedCaseInsensitiveContains("thread") })
        #expect(none.isEmpty)
    }
}
