import AppKit
import FabricUI
import Testing

/// The autocomplete list's rows (DESIGN.md C58, Slack's `message-actions/060` and `composer/005`): 36 pt rows with the
/// 24 pt emoji or avatar, the title with the typed part on Slack's pale yellow, a grey detail, and the keyboard row as a
/// full-bleed blue bar with white words that the row draws itself, never the table's grey unemphasised selection.
@MainActor
struct SuggestionRowsTests {
    /// `:red_circle:` and `:white_circle:` for ":circle", then a person: the first row is chosen, so its row view draws
    /// the bar, its words are white and the typed part sits on the deeper yellow in dark blue; the second's typed part
    /// sits on the pale yellow in the message text's colour; each emoji row shows its emoji 16 pt in with the title 12 pt
    /// after it, and the person's row shows Slack's default avatar and the user ID in grey. Moving the choice moves the
    /// bar and the colours with it.
    @Test func rowsAreSlacksWithTheChosenRowFullBleed() throws {
        // Arrange
        let popup = AutocompletePopup(presentation: .offscreen(SurfaceRecorder()))
        popup.panel.setFrame(CGRect(x: 0, y: 0, width: 320, height: 3 * 36), display: false)
        let circles = try ["red_circle", "white_circle"].map { try #require(EmojiTable.entry(named: $0)) }
        let rows = circles.map { AutocompleteSuggestion(title: $0.shortcode, insertion: .text($0.emoji), leading: .emoji($0.emoji)) }
        let alice = AutocompleteSuggestion(title: "Alice", insertion: .text("Alice"), leading: .person(userID: "@alice:example.org"), detail: "@alice:example.org")

        // Act
        popup.show(rows + [alice], typed: "circle", selected: 0, at: SuggestionPlacement(caret: nil, composer: nil, rows: 3, commands: false))
        let cells = (0..<3).compactMap { popup.table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SuggestionCell }
        let bars = (0..<3).compactMap { popup.table.rowView(atRow: $0, makeIfNecessary: true) as? AutocompleteRowView }
        cells.forEach { $0.layoutSubtreeIfNeeded() }
        let opened = (bars: bars.map(\.chosen), ink: cells.map(\.titleInk), fill: cells.map(\.matchFill), matchInk: cells.map(\.matchInk))
        popup.select(1)
        let moved = (bars: bars.map(\.chosen), ink: cells.map(\.titleInk), fill: cells.map(\.matchFill))

        // Assert
        #expect(popup.table.rowHeight == 36 && popup.table.selectionHighlightStyle == .none)
        #expect(cells.count == 3 && bars.count == 3)
        #expect(opened.bars == [true, false, false])
        #expect(opened.ink == [.onPrimary, .composerText, .composerText])
        #expect(opened.fill.prefix(2) == [.suggestionMatchSelected, .suggestionMatch])
        #expect(opened.matchInk.prefix(2) == [.suggestionMatchSelectedText, .composerText])
        #expect(SuggestionCell.match(of: "circle", in: ":red_circle:") == NSRange(location: 5, length: 6))
        #expect(cells[0].emoji.stringValue == circles[0].emoji && !cells[0].emoji.isHidden && cells[0].avatar == nil)
        #expect(cells[0].label.frame.minX == SuggestionCell.inset + SuggestionCell.picture + SuggestionCell.pictureGap)
        #expect(cells[2].avatar?.content == .defaultAvatar(userID: "@alice:example.org") && cells[2].avatar?.frame.width == 24)
        #expect(cells[2].detail.stringValue == "@alice:example.org" && !cells[2].detail.isHidden && cells[2].detailInk == .metaText)
        #expect(cells[2].detail.frame.minX == cells[2].label.frame.maxX + SuggestionCell.detailGap)
        #expect(moved.bars == [false, true, false])
        #expect(moved.ink == [.composerText, .onPrimary, .composerText])
        #expect(moved.fill.prefix(2) == [.suggestionMatch, .suggestionMatchSelected])
    }

    /// The emoji table finds `:name:`s as Slack's list orders them: a short name equal to the text first, then those
    /// starting with it, then those holding it, each in the table's order; a second short name counts as the first does.
    @Test func emojiSearchPutsTheExactNameFirst() {
        // Arrange
        let texts = ["smile", "thumbsup", "circle"]

        // Act
        let found = texts.map { EmojiTable.search($0, limit: 5).map { $0.shortNames[0] } }

        // Assert
        #expect(found[0].first == "smile" && found[0].dropFirst().allSatisfy { $0.hasPrefix("smile") }, "\(found[0])")
        #expect(found[1].first == "+1")
        #expect(found[2].allSatisfy { $0.contains("circle") } && found[2].count == 5, "\(found[2])")
        #expect(EmojiTable.search("", limit: 5).isEmpty)
    }
}
