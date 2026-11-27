import AppKit
import FabricComponents
import FabricTestScratchTesting
import FabricUI
import Testing

/// Ledger C-424: after "/" the command list showed eight commands with no section labels, and nothing said that /leave,
/// /ban and more lay below /join. Each section's label stands before its first command, the list's foot fades while
/// more lies below, and a command chosen with the keyboard is never under that fade; at the list's end the fade goes.
@MainActor
struct CommandListSectionsTests {
    /// Twelve commands in three sections, chosen one after another from the first to the last.
    @Test func sectionsAreLabelledAndTheFootSaysMoreLiesBelow() throws {
        // Arrange
        let popup = AutocompletePopup(presentation: .offscreen(SurfaceRecorder()))
        let kinds = [("Message", ["me", "shrug", "plain", "spoiler"]), ("Conversation", ["myroomnick", "topic", "invite", "join", "leave"]), ("Moderation", ["ban", "unban", "kick"])]
        let commands = kinds.flatMap { kind in
            kind.1.map { AutocompleteSuggestion(title: "/" + $0, insertion: .text("/" + $0 + " "), detail: "what it does", section: kind.0) }
        }
        let placement = SuggestionPlacement(
            caret: nil, composer: CGRect(x: 0, y: 0, width: 600, height: 80), rows: commands.count, sections: AutocompletePopup.sectionCount(in: commands), commands: true)
        let clip = try #require(popup.table.enclosingScrollView?.contentView)

        // Act
        popup.show(commands, typed: "", selected: 0, at: placement)
        let heading = try #require(popup.table.view(atColumn: 0, row: try checkedRow(0, of: popup.table.numberOfRows, "the command list"), makeIfNecessary: true) as? ComposerCompletionSectionHeader)
        heading.layoutSubtreeIfNeeded()
        let fadedAtFirst = !popup.moreBelow.isHidden
        var problems: [String] = []
        for index in commands.indices.dropFirst() {
            popup.select(index)
            let row = try #require(popup.row(ofSuggestion: index))
            let rect = popup.table.rect(ofRow: row)
            let visible = clip.documentVisibleRect
            let clearOfFade = popup.moreBelow.isHidden ? visible.maxY : visible.maxY - popup.moreBelow.frame.height
            if rect.minY < visible.minY - 0.5 || rect.maxY > clearOfFade + 0.5 {
                problems.append("\(commands[index].title) at \(rect) in \(visible), clear of the fade above \(clearOfFade)")
            }
            if row > 0, case .section = popup.lines[row - 1], popup.table.rect(ofRow: row - 1).minY < visible.minY - 0.5 {
                problems.append("\(commands[index].title)'s label is out of view")
            }
        }

        // Assert
        #expect(popup.sectionTitles == ["Message", "Conversation", "Moderation"])
        #expect(popup.lines.prefix(2) == [.section("Message"), .suggestion(0)])
        #expect(popup.row(ofSuggestion: 4).map { popup.lines[$0 - 1] } == .section("Conversation"))
        #expect(heading.label.stringValue == "Message" && heading.label.frame.minX == CompactListRowVariant.completionInset)
        #expect(popup.panel.frame.height == CGFloat(SuggestionPlacement.visibleRows) * SuggestionPlacement.rowHeight)
        #expect(fadedAtFirst, "the list's foot does not say that more lies below")
        #expect(problems.isEmpty, "\(problems)")
        #expect(popup.moreBelow.isHidden, "the fade stays at the list's end")
    }

    /// A list that fits shows no fade, and an unsectioned list (people, emoji) has no labels.
    @Test func aListThatFitsHasNoFadeAndPeopleHaveNoLabels() {
        // Arrange
        let popup = AutocompletePopup(presentation: .offscreen(SurfaceRecorder()))
        let people = ["Ava", "Ben", "Cleo"].map { AutocompleteSuggestion(title: $0, insertion: .text($0), leading: .person(userID: "@\($0.lowercased()):example.org")) }
        let placement = SuggestionPlacement(caret: nil, composer: CGRect(x: 0, y: 0, width: 600, height: 80), rows: people.count, commands: false)

        // Act
        popup.show(people, typed: "", selected: 0, at: placement)

        // Assert
        #expect(popup.sectionTitles.isEmpty && popup.lines == [.suggestion(0), .suggestion(1), .suggestion(2)])
        #expect(popup.moreBelow.isHidden)
        #expect(AutocompletePopup.sectionCount(in: people) == 0)
    }
}
