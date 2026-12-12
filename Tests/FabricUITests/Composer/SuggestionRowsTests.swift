import AppKit
import FabricComponents
import FabricUI
import Testing

/// The autocomplete list's rows (DESIGN.md C58, Slack's `message-actions/060` and `composer/030`): 32 pt rows with the
/// 20 pt emoji or avatar, the title with the typed part on Slack's pale yellow, a grey detail, and the keyboard row as a
/// full-bleed blue bar with white words that the row draws itself, never the table's grey unemphasised selection.
@MainActor
struct SuggestionRowsTests {
    @Test func longMentionAddressesKeepTheirServerWhenTheHighlightMoves() throws {
        let popup = AutocompletePopup(presentation: .offscreen(SurfaceRecorder()))
        popup.panel.setFrame(CGRect(x: 0, y: 0, width: 320, height: 64), display: false)
        let ids = ["east", "west"].map { "@robin.with.a.long.shared.local.part:\($0).example" }
        let rows = ids.map { AutocompleteSuggestion(title: "Robin Ellis", insertion: .text($0), leading: .person(userID: $0), detail: $0) }
        popup.show(rows, typed: "robin", selected: 0, at: SuggestionPlacement(caret: nil, composer: nil, rows: 2, commands: false), engaged: true)
        for index in rows.indices {
            popup.select(index)
            let cell = try #require(popup.table.view(atColumn: 0, row: index, makeIfNecessary: true) as? SuggestionCell)
            cell.layoutSubtreeIfNeeded()
            let line = cell.detail.attributedStringValue
            let paragraph = try #require(unsafe line.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
            #expect(line.string == ids[index] && cell.toolTip == ids[index])
            #expect(line.size().width > cell.detail.bounds.width)
            #expect(paragraph.lineBreakMode == .byTruncatingHead)
        }
    }

    /// `:red_circle:` and `:white_circle:` for ":circle", then a person: the first row is chosen, so its row view draws
    /// the bar and white words, its typed part underlined, and the others mark it in gold. Each emoji sits 16 pt in, with the title 8 pt
    /// after it, and the person's row shows Slack's default avatar and the user ID in grey. Moving the choice moves the
    /// bar and the colours with it.
    @Test func rowsAreSlacksWithTheChosenRowFullBleed() throws {
        // Arrange
        let popup = AutocompletePopup(presentation: .offscreen(SurfaceRecorder()))
        popup.panel.setFrame(CGRect(x: 0, y: 0, width: 320, height: 3 * 32), display: false)
        let circles = try ["red_circle", "white_circle"].map { try #require(EmojiTable.entry(named: $0)) }
        let rows = circles.map { AutocompleteSuggestion(title: $0.shortcode, insertion: .text($0.emoji), leading: .emoji($0.emoji)) }
        let alice = AutocompleteSuggestion(title: "Alice", insertion: .text("Alice"), leading: .person(userID: "@alice:example.org"), detail: "@alice:example.org")

        // Act
        popup.show(rows + [alice], typed: "circle", selected: 0, at: SuggestionPlacement(caret: nil, composer: nil, rows: 3, commands: false), engaged: true)
        let cells = (0..<3).compactMap { popup.table.view(atColumn: 0, row: $0, makeIfNecessary: true) as? SuggestionCell }
        let bars = (0..<3).compactMap { popup.table.rowView(atRow: $0, makeIfNecessary: true) as? AutocompleteRowView }
        cells.forEach { $0.layoutSubtreeIfNeeded() }
        let opened = (bars: bars.map(\.chosen), ink: cells.map(\.titleInk), words: cells.map { $0.attributedTitle() })
        popup.select(1)
        let moved = (bars: bars.map(\.chosen), ink: cells.map(\.titleInk), words: cells.map { $0.attributedTitle() })

        // Assert
        #expect(popup.table.rowHeight == 32 && popup.table.selectionHighlightStyle == .none)
        #expect(cells.count == 3 && bars.count == 3)
        #expect(opened.bars == [true, false, false])
        #expect(opened.ink == [.onPrimary, .composerText, .composerText])
        for state in [opened, moved] {
            for (word, ink) in zip(state.words.prefix(2), state.ink) {
                let expected = NSMutableAttributedString(
                    string: word.string, attributes: [.font: SuggestionCell.titleFont, .foregroundColor: FabricColor.color(ink)])
                let range = try #require(SuggestionCell.match(of: "circle", in: word.string))
                if ink == .onPrimary {
                    expected.addAttribute(.underlineStyle, value: NSUnderlineStyle.single.rawValue, range: range)
                } else {
                    expected.addAttributes(
                        [.foregroundColor: FabricColor.color(.suggestionMatchText), .backgroundColor: FabricColor.color(.suggestionMatch)], range: range)
                }
                #expect(word == expected)
            }
        }
        #expect(SuggestionCell.match(of: "circle", in: ":red_circle:") == NSRange(location: 5, length: 6))
        #expect(cells[0].emoji.stringValue == circles[0].emoji && !cells[0].emoji.isHidden && cells[0].avatar == nil)
        #expect(cells[0].label.frame.minX == 16 + 20 + 8 as CGFloat)
        #expect(cells[2].avatar?.content == .person("@alice:example.org") && cells[2].avatar?.frame.width == 20)
        #expect(cells[2].detail.stringValue == "@alice:example.org" && !cells[2].detail.isHidden && cells[2].detailInk == .metaText)
        #expect(cells[2].detail.frame.minX == cells[2].label.frame.maxX + SuggestionCell.detailGap)
        #expect(moved.bars == [false, true, false])
        #expect(moved.ink == [.composerText, .onPrimary, .composerText])
    }

    /// The emoji table finds `:name:`s as Slack's list orders them: a short name equal to the text first, then those
    /// starting with it, then those holding it, the shortest name first in each (audit G64); a second short name counts
    /// as the first does.
    @Test func emojiSearchPutsTheExactNameFirst() {
        // Arrange
        let texts = ["smile", "thumbsup", "circle", "wa"]

        // Act
        let found = texts.map { EmojiTable.search($0, limit: 5, byName: false).map { $0.shortNames[0] } }

        // Assert
        #expect(found[0] == ["smile", "smiley", "smile_cat", "smiley_cat", "sweat_smile"], "\(found[0])")
        #expect(Array(found[3].prefix(3)) == ["wave", "watch", "waffle"], "\(found[3])")
        #expect(found[1].first == "+1")
        #expect(found[2].allSatisfy { $0.contains("circle") } && found[2].count == 5, "\(found[2])")
        #expect(EmojiTable.search("", limit: 5).isEmpty)
    }

    /// The `:` list names each emoji by the short name it was found by, and after the names holding the text it adds those
    /// holding its letters in order, the tightest spread first, as Slack's list adds `:beach_with_umbrella:` for "thu".
    @Test func emojiSuggestionsAddScatteredMatchesByTheirMatchedName() {
        // Act
        let found = EmojiTable.suggestions(for: "thu", limit: 200)
        let names = found.map(\.name)
        let direct = EmojiTable.search("thu", limit: 200, byName: false)

        // Assert
        #expect(found.first?.shortcode == ":thumbsup:", "\(names.prefix(3))")
        #expect(found.prefix(direct.count).map(\.entry) == direct)
        #expect(found.dropFirst(direct.count).allSatisfy { !$0.name.contains("thu") })
        #expect(names.contains("beach_with_umbrella") && names.contains("bathtub"))
        #expect(names.firstIndex(of: "bathtub") ?? .max < names.firstIndex(of: "beach_with_umbrella") ?? .max)
        #expect(EmojiTable.suggestions(for: "zqx", limit: 5).isEmpty)
    }

    /// A row marks the typed text where it stands whole; an emoji row found by scattered letters marks each run of them,
    /// and other rows mark nothing.
    @Test func scatteredMatchesAreMarkedRunByRun() {
        // Act
        let whole = SuggestionCell.matches(of: "thu", in: ":thumbsup:", scattered: true)
        let runs = SuggestionCell.matches(of: "thu", in: ":beach_with_umbrella:", scattered: true)
        let person = SuggestionCell.matches(of: "thu", in: ":beach_with_umbrella:", scattered: false)

        // Assert
        #expect(whole == [NSRange(location: 1, length: 3)])
        #expect(runs == [NSRange(location: 9, length: 2), NSRange(location: 12, length: 1)])
        #expect(person.isEmpty)
    }

    /// The account's recently used emoji lead their own kind of match, the most recent first, and never jump a kind: a
    /// recent emoji found by scattered letters still follows every name that starts with the text.
    @Test func recentEmojiLeadTheirKindOfMatch() {
        // Act
        let plain = EmojiTable.suggestions(for: "thu", limit: 200).map(\.name)
        let used = EmojiTable.suggestions(for: "thu", limit: 200, recent: ["🛁", "👎", "⛈️"]).map(\.name)

        // Assert
        #expect(plain.prefix(3) == ["thumbsup", "thumbsdown", "thunder_cloud_and_rain"], "\(plain.prefix(3))")
        #expect(used.prefix(3) == ["thumbsdown", "thunder_cloud_and_rain", "thumbsup"], "\(used.prefix(3))")
        #expect(used.firstIndex(of: "bathtub") ?? .max > used.firstIndex(of: "hand_with_index_finger_and_thumb_crossed") ?? .max)
        #expect(Set(used) == Set(plain))
    }
}
