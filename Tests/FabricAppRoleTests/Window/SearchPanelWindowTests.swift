import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricPresentation
import FabricSearch
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Synchronization
import Testing

/// The toolbar's suggestions panel (DESIGN.md §3.6.8.2) in the composed window: rows, quick filters, recent
/// searches, completion after each filter name, the one-line rows, the keyboard, one letter, ⌥⌘F, the pointer, the
/// first click and VoiceOver. Each test names the mistake it fails on.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPanelWindowTests {
    /// A window of `rooms` rooms with `messages` messages each, room 0 shown, the field with `recents`
    /// as its recent searches and `previews` as its message previews.
    static func launch(
        rooms: Int = 2, messages: Int = 0, recents: [String] = [], previews: (any SearchMessagePreviewing)? = nil
    ) async throws -> (OpenWindow, SearchFieldController) {
        let open = try await OpenWindow.launch(rooms: rooms, messages: messages)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let field = open.window.searchField
        field.driver.feeds.recents = InMemoryRecentSearches(recents)
        if let previews {
            field.driver.feeds.previews = previews
        }
        return (open, field)
    }

    /// Focuses the field as ⌘F does and waits for the panel's answers.
    static func focus(_ open: OpenWindow, _ field: SearchFieldController) async {
        open.window.perform(.search)
        await field.driver.settled()
        await open.scene.settled {}
    }

    /// Types `text` as one change of the focused field, the caret at its end, and waits for the panel's answers.
    static func type(_ text: String, _ open: OpenWindow, _ field: SearchFieldController) async {
        open.window.window?.makeFirstResponder(field.field)
        field.field.stringValue = text
        (open.window.window?.firstResponder as? NSTextView)?.setSelectedRange(NSRange(location: (text as NSString).length, length: 0))
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        await field.driver.settled()
        await open.scene.settled {}
    }

    /// Sends the field editor's command `selector`, as a key does.
    @discardableResult
    static func key(_ selector: Selector, _ open: OpenWindow, _ field: SearchFieldController) async -> Bool {
        let editor = (open.window.window?.firstResponder as? NSTextView) ?? NSTextView()
        let taken = field.control(field.field, textView: editor, doCommandBy: selector)
        await field.driver.settled()
        await open.scene.settled {}
        return taken
    }

    /// The words of the panel's parts under the quick filters, top to bottom: headers, notices and rows, as drawn.
    static func words(of panel: SearchPanelView) -> [String] {
        let rows = panel.rowViews.map { $0.words.stringValue }
        return panel.headerViews.map { SearchPanelWords.header($0.header) } + panel.noticeViews.map(\.words.stringValue) + rows
    }

    /// S2: focused and empty, the panel lists the quick filters (In This Conversation, a conversation being open), the
    /// recent searches, the recent conversations and the key hints, word for word. Fails if a chip, a section or a hint
    /// is missing or reworded, or the recent searches are not newest first.
    @Test func focusedEmptyPanelShowsQuickFiltersRecentSearchesAndHints() async throws {
        // Arrange
        let (open, field) = try await Self.launch(recents: ["budget", "from:me has:link"])

        // Act
        await Self.focus(open, field)
        await open.scene.settle { field.driver.panel.headerViews.count == 2 }
        let panel = field.driver.panel
        let chips = panel.chipRow?.chipViews.map { $0.accessibilityLabel() ?? "" }
        let headers = panel.headerViews.map(\.header)
        let rows = panel.rowViews.map(\.row)
        let hints = panel.footer.hints
        let clear = panel.headerViews.first?.clearLink?.accessibilityLabel()
        let hidden = panel.isHidden
        await open.close()

        // Assert
        #expect(!hidden)
        #expect(chips == ["In This Conversation", "From Me", "Has a Link", "In a Thread", "More Filters"])
        #expect(headers == [.recentSearches, .recentConversations])
        #expect(Array(rows.prefix(2)) == [.recentSearch("budget"), .recentSearch("from:me has:link")])
        #expect(rows.dropFirst(2).allSatisfy { if case .recentConversation = $0 { true } else { false } })
        #expect(clear == "Clear")
        #expect(hints == ["↑ ↓ Select", "↩ Open", "⇥ Complete"])
    }

    /// The production panel offers and completes Mentions Me only when its account's answering engine supports it.
    @Test(arguments: [SearchEngineChoice.searchFile, .blindIndex])
    func theAnsweringEngineControlsTheMentionsChipAndCompletion(_ choice: SearchEngineChoice) async throws {
        // Arrange
        let engines = MessageSearchEngines(choice: choice, searchFile: RecordingFileEngine())
        let open = try await OpenWindow.launch(rooms: 2, search: engines)
        await open.waitUntilOwned()
        let field = open.window.searchField
        let capable = choice == .searchFile

        // Act
        await Self.focus(open, field)
        await open.scene.settle { field.driver.panel.chipRow?.chipViews.contains { $0.chip == .more } == true }
        await field.driver.settled()
        let chip = field.driver.panel.chipRow?.chipViews.first { $0.chip == .mentionsMe }
        let label = chip?.accessibilityLabel()
        if let chip {
            _ = chip.accessibilityPerformPress()
        }
        let written = field.field.stringValue
        await Self.type("mentions:", open, field)
        let values = field.driver.panel.rowViews.map(\.row)
        await open.close()

        // Assert
        #expect(label == (capable ? "Mentions Me" : nil))
        #expect(written == (capable ? "mentions:me " : ""))
        #expect(values.contains(.value(.mentions, .me)) == capable)
    }

    /// S3: typing "Room" lists "Search for Room", "Search in Room 0" (room 0 is open), the filter the word names ("In Room
    /// 0") below the conversations. Fails if the query row's words change, "Search in" is missing with a conversation
    /// open, a section moves, or the first row is not selected.
    @Test func typingShowsTheQueryRowsAndConversations() async throws {
        // Arrange
        let (open, field) = try await Self.launch(rooms: 3)
        await Self.focus(open, field)

        // Act
        await Self.type("Room", open, field)
        await open.scene.settle { field.driver.panel.headerViews.map(\.header) == [.conversations, .filters] }
        let panel = field.driver.panel
        let words = panel.rowViews.map { $0.words.stringValue }
        let headers = panel.headerViews.map(\.header)
        let selection = panel.selection
        let chips = panel.chipRow?.chipViews.count
        await open.close()

        // Assert
        #expect(words.first == "Search for \u{2068}Room\u{2069}")
        #expect(words.dropFirst().first.map { $0.hasPrefix("Search in \u{2068}") && $0.contains("Room 0") } == true, "\(words)")
        #expect(headers == [.conversations, .filters])
        #expect(chips == 5, "the quick filters stay under the field while typing")
        #expect(words.last.map { $0.hasPrefix("In \u{2068}") && $0.contains("Room") } == true, "\(words)")
        #expect(words.dropFirst(2).dropLast().sorted() == ["Room 0", "Room 1", "Room 2"], "\(words)")
        #expect(selection == .row(0))
    }

    /// The field and the panel are one surface, as Slack's field grows into its panel (`search/005` to `search/008`):
    /// focused, the field widens and draws as the panel's first row (no fill of its own), inside the panel's frame, and
    /// the panel is the field and 12 pt each side, at most 720 pt, and ends before Help (which the toolbar draws over
    /// the content); closed by Escape, the field is the band's again at its own width. Fails if the panel hangs under the
    /// field, runs under Help, or the field keeps the row's look after.
    @Test func fieldAndPanelAreOneSurface() async throws {
        // Arrange
        let (open, field) = try await Self.launch()
        let band = field.field
        let restingWidth = band.frame.width

        // Act
        await Self.focus(open, field)
        let panel = field.driver.panel
        let host = open.window.shell.field
        let fieldFrame = band.convert(band.bounds, to: host)
        let help = open.window.toolbar.band.help
        let helpFrame = help.convert(help.bounds, to: host)
        let shown = (band.drawsAsPanelRow, panel.frame, host.bounds.width)
        let editorSize = (band.currentEditor() as? NSTextView)?.font?.pointSize
        let editorKeptFocus = field.focused && open.window.window?.firstResponder === band.currentEditor()
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        let closed = (band.drawsAsPanelRow, band.frame.width, panel.isHidden)
        await open.close()

        // Assert
        #expect(shown.0)
        #expect(editorKeptFocus)
        #expect(shown.1.contains(fieldFrame), "panel \(shown.1), field \(fieldFrame)")
        #expect(editorSize == 15)
        #expect(fieldFrame.minY >= shown.1.minY && fieldFrame.maxY <= shown.1.minY + 44, "the editor sits inside the first row")
        #expect(shown.1.width == fieldFrame.width + 24, "\(shown.1), field \(fieldFrame)")
        let room = helpFrame.minX - ToolbarBandView.searchBeforeHelp + 12 - shown.1.minX
        #expect(shown.1.width == min(720, room, shown.2 - 8 - shown.1.minX), "Slack's 720 pt where there is room: \(shown.1), room \(room)")
        #expect(shown.1.maxX <= helpFrame.minX, "Help would draw over the panel: \(shown.1) \(helpFrame)")
        #expect(closed.0 == false && closed.1 == restingWidth && closed.2, "\(closed) resting \(restingWidth)")
    }

    /// Q17: choosing a quick filter writes its clause into the field and keeps the panel open on it. Fails if the chip
    /// runs a search, closes the panel, or writes another clause.
    @Test func quickFilterWritesItsClause() async throws {
        // Arrange
        let (open, field) = try await Self.launch()
        await Self.focus(open, field)
        let chip = try #require(field.driver.panel.chipRow?.chipViews.first { $0.chip == .fromMe })

        // Act
        _ = chip.accessibilityPerformPress()
        await field.driver.settled()
        let text = field.field.stringValue
        let shown = !field.driver.panel.isHidden
        let searched = open.window.search?.isOpen == true
        await open.close()

        // Assert
        #expect(text == "from:me ")
        #expect(shown)
        #expect(!searched)
    }

    /// O6: a recent search runs again (the field shows it, the results open) and becomes the newest; its cross removes
    /// one, Clear removes the rest. Fails if choosing it only fills the field, or the cross or Clear leaves it listed.
    @Test func recentSearchRunsAgainAndCanBeRemoved() async throws {
        // Arrange
        let (open, field) = try await Self.launch(messages: 1, recents: ["Room", "message", "budget"])
        await Self.focus(open, field)
        await open.scene.settle { field.driver.panel.rowViews.count >= 3 }

        // Act
        field.driver.act(onRow: 1)
        await field.driver.settled()
        let ran = (field.field.stringValue, open.window.search?.isOpen == true, open.window.search?.page.model.text.text)
        let afterRun = await field.driver.feeds.recents?.recent()
        open.window.searchField.escape()
        await Self.focus(open, field)
        await open.scene.settle { field.driver.panel.rowViews.first?.row == .recentSearch("message") }
        let row = try checked(2, of: field.driver.panel.rowViews, "the search panel's recent rows")
        field.driver.panel.select(.row(2))
        _ = row.remove.accessibilityPerformPress()
        await field.driver.settled()
        let afterRemove = await field.driver.feeds.recents?.recent()
        let clear = try #require(field.driver.panel.headerViews.first?.clearLink)
        _ = clear.accessibilityPerformPress()
        await field.driver.settled()
        let afterClear = await field.driver.feeds.recents?.recent()
        let headers = field.driver.panel.headerViews.map(\.header)
        await open.close()

        // Assert
        #expect(ran.0 == "message" && ran.1 && ran.2 == "message", "\(ran)")
        #expect(afterRun == ["message", "Room", "budget"])
        #expect(afterRemove == ["message", "Room"])
        #expect(afterClear == [])
        #expect(!headers.contains(.recentSearches))
    }

    /// S5: after each filter name and its colon the panel lists that filter's values only: Me and people after `from:`,
    /// conversations after `in:`, eight dates after `before:`, the kinds after `has:`; choosing one writes the clause and
    /// a space. Fails if the query rows show at a modifier, or a value is written beside what was typed.
    @Test func completionFollowsEachFilterName() async throws {
        // Arrange
        let (open, field) = try await Self.launch(rooms: 2)
        await Self.focus(open, field)

        // Act
        await Self.type("from:", open, field)
        let from = field.driver.panel.rowViews.map(\.row)
        await Self.type("in:Room", open, field)
        await open.scene.settle { field.driver.panel.rowViews.count == 2 }
        let inRows = field.driver.panel.rowViews.map { $0.words.stringValue.replacingOccurrences(of: "#", with: "") }.sorted()
        await Self.type("before:", open, field)
        let dates = field.driver.panel.rowViews.count
        await Self.type("budget has:im", open, field)
        let has = field.driver.panel.rowViews.map(\.row)
        await Self.key(#selector(NSResponder.insertTab(_:)), open, field)
        let completed = field.field.stringValue
        await open.close()

        // Assert
        #expect(from == [.value(.from, .me)])
        #expect(inRows == ["Room 0", "Room 1"])
        #expect(dates == 8)
        #expect(has == [.value(.has, .fixed(.image))])
        #expect(completed == "budget has:image ")
    }

    /// S7, S8, S9: one line each, in the catalogue's words. Fails if a sentence changes or rows show beside it.
    @Test func oneLineRowsSayWhatIsWrong() async throws {
        // Arrange
        let (open, field) = try await Self.launch()
        await Self.focus(open, field)
        var shown: [[String]] = []

        // Act
        for text in ["budget to:", "bu*", "from:zzzz", "before:someday"] {
            await Self.type(text, open, field)
            shown.append(Self.words(of: field.driver.panel))
        }
        await open.close()

        // Assert
        #expect(
            shown == [
                ["Fabric has no to:. Use with: or mentions:"], ["Type at least 3 letters before *"], ["No person named “\u{2068}zzzz\u{2069}”"],
                ["Can't read the date “\u{2068}someday\u{2069}”"],
            ])
    }

    /// The keyboard: ↓ moves, Tab completes a modifier begun, Return runs the search, the first Escape closes the panel and
    /// keeps the text, the second clears the field and closes the results. Fails if Tab leaves `fr`, Return does not
    /// search, or one Escape clears the text.
    @Test func keyboardCompletesRunsAndEscapes() async throws {
        // Arrange
        let (open, field) = try await Self.launch(messages: 1)
        await Self.focus(open, field)

        // Act
        await Self.type("message fr", open, field)
        let tab = await Self.key(#selector(NSResponder.insertTab(_:)), open, field)
        let afterTab = field.field.stringValue
        await Self.type("message", open, field)
        await Self.key(#selector(NSResponder.moveDown(_:)), open, field)
        await Self.key(#selector(NSResponder.moveUp(_:)), open, field)
        await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
        await open.scene.settle { open.window.search?.isOpen == true }
        let searched = open.window.search?.page.model.text.text
        await Self.type("message", open, field)
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        let afterFirst = (field.field.stringValue, field.driver.panel.isHidden, open.window.search?.isOpen == true)
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        let afterSecond = (field.field.stringValue, open.window.search?.isOpen == true)
        await open.close()

        // Assert
        #expect(tab)
        #expect(afterTab == "message from:")
        #expect(searched == "message")
        #expect(afterFirst == ("message", true, true))
        #expect(afterSecond == ("", false))
    }

    /// M17, the owner's report: one letter typed asks no message previews and shows no message rows, while three letters
    /// do, each a bordered, rounded card as Slack's recent messages are (`search/008`). Fails if a letter reaches the
    /// message feed, a message row shows for it, or a preview is drawn as a plain row.
    @Test func oneLetterShowsNoMessageRows() async throws {
        // Arrange
        let feed = CountingPreviews()
        let (open, field) = try await Self.launch(previews: feed)
        await Self.focus(open, field)

        // Act
        await Self.type("m", open, field)
        let one = (feed.asked, field.driver.panel.headerViews.map(\.header))
        await Self.type("mes", open, field)
        let three = (feed.asked, field.driver.panel.headerViews.map(\.header))
        let card = field.driver.panel.rowViews.first { if case .message = $0.row { true } else { false } }?.card
        let drawn = (card?.isHidden, card?.layer?.borderWidth, card?.layer?.cornerRadius)
        await open.close()

        // Assert
        #expect(one.0 == [])
        #expect(!one.1.contains(.messages))
        #expect(three.0 == ["mes"])
        #expect(three.1.contains(.messages))
        #expect(drawn.0 == false && drawn.1 == 1 && drawn.2 == 8, "a message preview is a bordered, rounded card: \(drawn)")
    }

    /// A message suggestion opens its own event as a preview and selects its card when the results arrive.
    @Test func aMessageSuggestionSelectsTheResultThatItOpens() async throws {
        // Arrange
        let (open, field) = try await Self.launch(messages: 2)
        let otherRoom = try #require(open.rooms.last)
        let search = try #require(open.window.search)
        await open.scene.settled { search.page.model.choose(SearchResultKind.files) }
        let history = open.window.history.entries
        await Self.focus(open, field)
        await Self.type("message", open, field)
        let row = try #require(field.driver.panel.rowViews.first { view in
            if case .message(let preview) = view.row { return preview.room == otherRoom }
            return false
        })
        let message: SearchMessagePreview? = if case .message(let preview) = row.row { preview } else { nil }
        let preview = try #require(message)

        // Act
        let pressed = row.accessibilityPerformPress()
        await open.scene.settle {
            open.session.shownRoom == otherRoom && search.page.cards.contains { $0.result.record.event == preview.event && $0.chosen }
        }
        let picked = search.page.chosen
        let kind = search.page.model.kind
        let shown = open.session.shownRoom
        let resultsOpen = search.isOpen
        let historyAfter = open.window.history.entries
        await open.close()

        // Assert
        #expect(pressed)
        #expect(picked == preview.event)
        #expect(kind == .messages)
        #expect(shown == otherRoom)
        #expect(resultsOpen)
        #expect(historyAfter == history)
    }

    /// ⌥⌘F (Find in Conversation) writes `in:` and the open conversation at the start of the field, a space and the caret
    /// after it (Q14, S21). The field still names the account in its placeholder.
    @Test func findInConversationWritesInClause() async throws {
        // Arrange
        let (open, field) = try await Self.launch(messages: 1)
        await open.scene.settle { open.window.canPerform(.findInConversation) }

        // Act
        open.window.perform(.findInConversation)
        await field.driver.settled()
        let text = field.field.stringValue
        let caret = (open.window.window?.firstResponder as? NSTextView)?.selectedRange().location
        let placeholder = field.field.placeholderString
        await open.close()

        // Assert
        #expect(text == "in:\"\u{2003}Room 0\" ", "\(text)")
        #expect(caret == 13, "\(String(describing: caret))")
        #expect(placeholder == "Search all of \u{2068}fabric.test\u{2069}")
    }

    /// The pointer over a row selects it and opens nothing: the conversation shown, the field's text and the results stay.
    /// Fails if hovering a row acts on it.
    @Test func hoveringARowNeverOpensIt() async throws {
        // Arrange
        let (open, field) = try await Self.launch(rooms: 3)
        await Self.focus(open, field)
        await Self.type("Room", open, field)
        await open.scene.settle { field.driver.panel.rowViews.count == 6 }
        let panel = field.driver.panel
        let target = panel.rowViews[5]
        let point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)

        // Act
        panel.hover.pointerSource = { point }
        panel.hover.recompute(.move)
        await open.scene.settled {}
        let selection = panel.selection
        let shown = open.session.shownRoom
        let text = field.field.stringValue
        let searched = open.window.search?.isOpen == true
        await open.close()

        // Assert
        #expect(selection == .row(5))
        #expect(shown == open.rooms[0])
        #expect(text == "Room")
        #expect(!searched)
    }

    /// No part of the panel takes the first click that only brings Fabric forward: chips, rows, the cross, Clear. Fails
    /// if any of them answers `acceptsFirstMouse` with true (an `NSButton` chip would).
    @Test func theFirstClickThatBringsFabricForwardDoesNothing() async throws {
        // Arrange
        let (open, field) = try await Self.launch(recents: ["budget"])
        await Self.focus(open, field)
        await open.scene.settle { !field.driver.panel.rowViews.isEmpty }
        let panel = field.driver.panel
        panel.select(.row(0))

        // Act
        var parts: [NSView] = panel.chipRow?.chipViews ?? []
        parts += panel.rowViews as [NSView]
        parts += panel.rowViews.map(\.remove) as [NSView]
        parts += panel.headerViews.compactMap(\.clearLink) as [NSView]
        let taking = parts.filter { $0.acceptsFirstMouse(for: nil) }.map { String(describing: Swift.type(of: $0)) }
        let hits = panel.rowViews.compactMap { row in row.hitTest(CGPoint(x: row.frame.minX + 40, y: row.frame.minY + 10)) }
        await open.close()

        // Assert
        #expect(parts.count >= 9)
        #expect(taking.isEmpty, "\(taking)")
        #expect(hits.allSatisfy { !$0.acceptsFirstMouse(for: nil) })
    }

    /// VoiceOver reads the panel as a list: the quick filters a group of buttons, headers as text, each row with its kind.
    /// Fails if the panel stops being a list or a row reads without its kind.
    @Test func voiceOverReadsThePanelAsAListOfKinds() async throws {
        // Arrange
        let (open, field) = try await Self.launch(rooms: 2, recents: ["budget"])
        await Self.focus(open, field)
        await open.scene.settle { field.driver.panel.headerViews.count == 2 }
        let panel = field.driver.panel
        let empty = (panel.accessibilityRole(), panel.chipRow?.accessibilityRole(), panel.chipRow?.chipViews.map { $0.accessibilityRole() })
        let emptyKinds = panel.rowViews.map { $0.accessibilityRoleDescription() ?? "" }

        // Act
        await Self.type("Room", open, field)
        await open.scene.settle { panel.headerViews.map(\.header) == [.conversations, .filters] }
        let typedKinds = panel.rowViews.map { $0.accessibilityRoleDescription() ?? "" }
        let roles = Set(panel.rowViews.map { $0.accessibilityRole() })
        await open.close()

        // Assert
        #expect(empty.0 == .list)
        #expect(empty.1 == .group)
        #expect(empty.2?.allSatisfy { $0 == .button } == true)
        #expect(emptyKinds.first == "recent search")
        #expect(emptyKinds.dropFirst().allSatisfy { $0 == "conversation" })
        #expect(typedKinds == ["search", "search", "conversation", "conversation", "filter"], "\(typedKinds)")
        #expect(roles == [.row])
    }
}

/// What the new panel shows at one moment, by row key: the views, their tops, how often each was configured.
@MainActor
struct NewPanelFrame {
    /// Whether the panel is hidden.
    let hidden: Bool
    /// The rows' keys, top to bottom.
    let rows: [SearchPanelRowView.Key]
    /// Each row's view.
    let views: [SearchPanelRowView.Key: ObjectIdentifier]
    /// Each row's top.
    let tops: [SearchPanelRowView.Key: CGFloat]
    /// How many times each row's parts were set.
    let configured: [SearchPanelRowView.Key: Int]

    /// The frame `panel` shows now.
    init(_ panel: SearchPanelView) {
        hidden = panel.isHidden
        rows = panel.rowViews.map { SearchPanelRowView.key(of: $0.row) }
        views = Dictionary(panel.rowViews.map { (SearchPanelRowView.key(of: $0.row), ObjectIdentifier($0)) }, uniquingKeysWith: { first, _ in first })
        tops = Dictionary(panel.rowViews.map { (SearchPanelRowView.key(of: $0.row), $0.frame.minY) }, uniquingKeysWith: { first, _ in first })
        configured = Dictionary(panel.rowViews.map { (SearchPanelRowView.key(of: $0.row), $0.configurationCount) }, uniquingKeysWith: { first, _ in first })
    }
}

extension SearchPanelWindowTests {
    /// The first typed frame replaces the recents with the query and the matching room. Every frame after it, including
    /// the ones before each directory answer and the one that adds Filters, shows the room in the same window rectangle.
    @Test func matchingConversationStaysVisibleFromTheFirstTypedFrame() async throws {
        // Arrange
        let (open, field) = try await Self.launch(rooms: 1, recents: ["budget"])
        await Self.focus(open, field)
        let panel = field.driver.panel
        let room = try #require(field.driver.inputs.recentConversations.first)
        var frames: [CGRect?] = []
        var hasRecents: [Bool] = []
        var query: [String?] = []

        // Act
        for text in ["R", "Ro", "Roo", "Room"] {
            field.field.stringValue = text
            (field.field.currentEditor() as? NSTextView)?.setSelectedRange(NSRange(location: text.utf16.count, length: 0))
            field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
            frames.append(Self.visibleFrame(.conversation(room.room), in: panel))
            hasRecents.append(panel.headerViews.contains { $0.header == .recentSearches || $0.header == .recentConversations })
            query.append(panel.rowViews.first?.words.stringValue)
            await field.driver.settled()
            await open.scene.settled {}
            frames.append(Self.visibleFrame(.conversation(room.room), in: panel))
        }
        let addedFilter = panel.headerViews.contains { $0.header == .filters }
        await open.close()

        // Assert
        let first = try #require(frames.first.flatMap { $0 }, "the first typed frame lost the matching room")
        #expect(frames.allSatisfy { $0 == first }, "the room disappeared or moved in the window: \(frames)")
        #expect(hasRecents.allSatisfy { !$0 })
        #expect(query == ["R", "Ro", "Roo", "Room"].map { "Search for \u{2068}\($0)\u{2069}" })
        #expect(addedFilter)
    }

    /// The visible rectangle of a row in the assembled window, including its scroll view's clipping.
    private static func visibleFrame(_ key: SearchPanelRowView.Key, in panel: SearchPanelView) -> CGRect? {
        guard let row = panel.rowViews.first(where: { SearchPanelRowView.key(of: $0.row) == key }),
              row.isDescendant(of: panel), !row.isHiddenOrHasHiddenAncestor else {
            return nil
        }
        let visible = row.bounds.intersection(row.visibleRect)
        return visible.isEmpty ? nil : row.convert(visible, to: nil)
    }

    /// The owner's report of 2026-11-18 (the panel flickered with every letter), for the new panel: a letter that keeps a
    /// conversation listed keeps its row's view and place, before the letter's answer comes and after; the same text
    /// and answer again draws no row again. Fails if the panel makes its rows anew on each show, moves a row that stays,
    /// shows nothing between letters, or sets a row's parts again when it shows the same.
    @Test func typingLetterByLetterKeepsTheRowsThatStay() async throws {
        // Arrange
        let (open, field) = try await Self.launch(rooms: 3)
        await Self.focus(open, field)
        let panel = field.driver.panel
        await Self.type("Roo", open, field)
        await open.scene.settle { panel.headerViews.map(\.header).contains(.conversations) }
        let answeredRoo = NewPanelFrame(panel)

        // Act
        field.field.stringValue = "Room"
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        let waiting = NewPanelFrame(panel)
        await field.driver.settled()
        await open.scene.settled {}
        let answeredRoom = NewPanelFrame(panel)
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        await field.driver.settled()
        await open.scene.settled {}
        let again = NewPanelFrame(panel)
        await open.close()

        // Assert
        let conversations = answeredRoo.rows.filter { if case .conversation = $0 { true } else { false } }
        #expect(conversations.count == 3, "\(answeredRoo.rows)")
        for (name, frame) in [("Roo answered", answeredRoo), ("Room waiting", waiting), ("Room answered", answeredRoom), ("Room again", again)] {
            #expect(!frame.hidden && !frame.rows.isEmpty, "the panel showed nothing at \(name)")
        }
        for key in conversations {
            #expect(waiting.views[key] == answeredRoo.views[key] && waiting.tops[key] == answeredRoo.tops[key], "\(key) was made again or moved while Room's answer was on its way")
            #expect(answeredRoom.views[key] == answeredRoo.views[key], "\(key), which stayed, got another view")
        }
        #expect(again.views == answeredRoom.views && again.configured == answeredRoom.configured, "the same text and answer drew rows again")
    }

    /// An Accessibility client (VoiceOver, the acceptance runner) sets the field's value and confirms it without a text
    /// change reaching the field: the new panel reads the value then and runs it. Fails if the confirm acts on the text
    /// read before (nothing runs) or on a row of it.
    @Test func aValueSetFromOutsideAndConfirmedRunsTheSearch() async throws {
        // Arrange
        let (open, field) = try await Self.launch(rooms: 2, messages: 1)
        await Self.focus(open, field)

        // Act
        field.field.stringValue = "message"
        _ = field.field.sendAction(field.field.action, to: field.field.target)
        await field.driver.settled()
        await open.scene.settled {}
        let query = open.window.search?.page.model.text.text
        await open.close()

        // Assert
        #expect(query == "message")
    }

    /// Opening search through the window shows the suggestions that support the active account.
    @Test func openingSearchShowsTheWindowSuggestions() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        let field = open.window.searchField

        // Act
        await Self.focus(open, field)
        let visible = !field.driver.panel.isHiddenOrHasHiddenAncestor
        let chips = field.driver.panel.chipRow?.chipViews.map(\.chip)
        let instances = open.window.shell.field.subviews.filter { $0 is SearchPanelView }.count
        await open.close()

        // Assert
        #expect(visible)
        #expect(chips?.contains(.fromMe) == true)
        #expect(instances == 1)
    }

    /// Sign Out… takes the account's recent searches of the new panel with it, at once: a person's searches never stay
    /// in the window after they signed out (a privacy fault). Fails if the signed-out account's searches are still kept
    /// once the sign-in shows.
    @Test func signingOutLeavesNoRecentSearchInTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.post, "/_matrix/client/v3/logout", status: 200, body: "{}")
        let field = open.window.searchField
        let account = open.account.key
        let recents = try #require(field.driver.feeds.recents, "the window gives the panel the account's recent searches")
        await recents.remember("salary review")
        let before = await recents.recent()
        let leave = try #require(open.window.processParts?.leaveAccount)

        // Act
        let left = await open.scene.settled { await leave(account, .signOut) }
        await open.scene.settle { open.composition.signIn != nil }
        await open.scene.settled {}
        let after = await recents.recent()
        let kept = await field.driver.feeds.recents?.recent() ?? []
        await open.close()

        // Assert
        #expect(left)
        #expect(before == ["salary review"])
        #expect(after.isEmpty, "the signed-out account's recent searches stayed in memory: \(after)")
        #expect(!kept.contains("salary review"))
    }

    /// The owner's report of 2026-11-18 (people of his server he never wrote to did not appear), for the new panel: it
    /// reads the shipped panel's people source, so a name typed lists, after a rest in typing, the person the homeserver's
    /// user directory answers, whom this Mac does not know, with their picture. Fails if the new panel reads only the
    /// local directory or drops the directory's picture.
    @Test func typingANameListsTheHomeserversPeopleWithTheirPictures() async throws {
        // Arrange
        let previews = CountingPreviews()
        let (open, field) = try await Self.launch(previews: previews)
        let stranger = try UserId("@someone:fabric.test")
        let photoText = "mxc:" + "//fabric.test/someone"
        let photo = try MxcUri(photoText)
        open.scene.transport.answer(
            .post, "/_matrix/client/v3/user_directory/search", status: 200,
            body: #"{"limited":false,"results":[{"user_id":"@someone:fabric.test","display_name":"Someone Else","avatar_url":""# + photoText + #""}]}"#)
        await Self.focus(open, field)
        let people = try #require(field.driver.people)

        // Act
        await Self.type("someone", open, field)
        let message = try #require(field.driver.inputs.messages.first)
        let before = Self.visibleFrame(.message(message.event), in: field.driver.panel)
        await open.scene.time.advance(by: .seconds(1))
        await people.settled()
        await open.scene.settled {}
        let listed: [SearchPerson] = field.driver.panel.rowViews.compactMap {
            if case .person(let person, _) = $0.row { person } else { nil }
        }
        let after = Self.visibleFrame(.message(message.event), in: field.driver.panel)
        await open.close()

        // Assert
        #expect(listed.map(\.user) == [stranger])
        #expect(listed.first?.photo == photo)
        #expect(before != nil && before == after, "adding the homeserver's people moved the message: \(String(describing: before)) to \(String(describing: after))")
    }
}

/// A message feed that previews one message for any text and keeps what it was asked.
nonisolated final class CountingPreviews: SearchMessagePreviewing {
    /// The texts asked, in order.
    private let log = Mutex<[String]>([])

    /// The texts asked.
    var asked: [String] {
        log.withLock { $0 }
    }

    /// One preview of a message holding the text.
    func previews(_ request: SearchPreviewRequest) async -> [SearchMessagePreview] {
        log.withLock { $0.append(request.text) }
        return [
            SearchMessagePreview(
                event: try! EventId("$p:fabric.test"), room: try! RoomId("!room1:fabric.test"), sender: SearchSender(user: nil, name: "Carol"),
                context: .room(name: "Room 1", mark: .publicRoom), time: "9:00 AM", body: "\(request.text) here", marks: [request.text])
        ]
    }
}
