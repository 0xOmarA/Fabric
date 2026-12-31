import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricJSON
import FabricPresentation
import FabricSearch
import FabricSync
import FabricPlatform
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Testing

/// The toolbar's suggestions panel (DESIGN.md §3.6.8.2) in the composed window: rows, recent
/// searches, completion after each filter name, the one-line rows, the keyboard, one letter, ⌥⌘F, the pointer, the
/// first click and VoiceOver. Each test names the mistake it fails on.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchPanelWindowTests {
    /// The participants alone are indexed. Typing the sidebar's full, localized name must still open that group.
    @Test func aGeneratedGroupTitleWorksInTheSwitcherAndConversationFilter() async throws {
        let room = try RoomId("!group:fabric.test")
        let sam = try UserId("@sam:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join([SceneRoom(room: room, name: "", others: [sam])], in: account.key)
            try await scene.name(AppScene.alice, "Alice Chen", in: room, of: account.key)
            try await scene.name(sam, "Sam Ortiz", in: room, of: account.key)
        }
        await open.scene.settle { open.session.list.displayed.contains { $0.id == room } }
        let row = try #require(open.session.list.displayed.first { $0.id == room })
        let name = RoomListText.title(row.title, locale: Locale(identifier: "en_US_POSIX"))
        let field = open.window.searchField
        let window = try #require(open.window.window as? ShellWindow)
        _ = window.shortcuts.perform("navigation.switcher")
        await Self.typeWithoutRefocusing(name, open, field)
        let first = field.driver.panel.content.rows.first
        let source = open.window.seamResultsSource(of: open.session)
        let request = SearchPageRequest(text: name, kind: .conversations, sort: .newest)
        let page = try await source.page(request)
        let choices = try await source.values(of: .conversations, typed: name, for: request)
        await open.close()

        #expect(name.contains(" and "))
        guard case .conversation(let target, _)? = first, case .conversation(let result)? = page.items.first else {
            Issue.record("Missing the conversation named \(name)")
            return
        }
        #expect(target.room == room && result.conversation.room == room)
        #expect(choices.map(\.value) == [room.rawValue])
    }

    /// A window with its first room shown, recent queries and a fixture supporting typed people modifiers.
    static func launch(
        rooms: Int = 2, messages: Int = 0, recents: [String] = []
    ) async throws -> (OpenWindow, SearchFieldController) {
        let open = try await OpenWindow.launch(rooms: rooms, messages: messages)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let field = open.window.searchField
        field.driver.feeds.recents = InMemoryRecentSearches(recents)
        field.driver.feeds.abilities = { [.from, .with] }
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

    /// Types `text` into the field that already has the keyboard, as keys do, without focusing it again (focusing the
    /// field again ends its editing, which closes the panel and what opened it).
    static func typeWithoutRefocusing(_ text: String, _ open: OpenWindow, _ field: SearchFieldController) async {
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

    /// The words of the panel's parts, top to bottom: headers, notices and rows, as drawn.
    static func words(of panel: SearchPanelView) -> [String] {
        let rows = panel.rowViews.map { $0.words.stringValue }
        return panel.headerViews.map { SearchPanelWords.header($0.header) } + panel.noticeViews.map(\.words.stringValue) + rows
    }

    /// A header tab chosen while the panel is open and unsubmitted, as an Accessibility press chooses one without moving
    /// the keyboard, closes the panel and takes the keyboard out of the field; the typed text stays (C-366).
    @Test func choosingATabClosesTheUnsubmittedPanel() async throws {
        let (open, field) = try await Self.launch()
        await Self.type("budget", open, field)
        let openBefore = !field.driver.panel.isHidden && field.focused
        let tab = try #require([HeaderTab.threads, .pins, .files].first { open.window.header.shows($0) })

        open.window.header.select(tab)
        await field.driver.settled()
        await open.scene.settled {}
        let hidden = field.driver.panel.isHidden
        let focused = field.focused
        let text = field.field.stringValue
        await open.close()

        #expect(openBefore)
        #expect(hidden && !focused)
        #expect(text == "budget")
    }

    @Test func quickFiltersFollowTheQueryAndKeepTheEditorFocused() async throws {
        let (open, field) = try await Self.launch()
        field.driver.feeds.abilities = { .searchFile }
        await Self.focus(open, field)
        field.field.filters.performClick(nil)
        let panel = field.driver.panel
        #expect(panel.chipRow?.chips == SearchQuickFilter.allCases)
        await Self.typeWithoutRefocusing("budget -has:link from:me", open, field)
        let chips = try #require(panel.chipRow?.chipViews)
        for chip in chips {
            #expect(chip.visibleRect.height == chip.bounds.height)
        }
        #expect(chips.filter(\.applied).map(\.chip) == [.fromMe])
        chips.first { $0.chip == .hasLink }?.pressed()
        #expect(chips.filter(\.applied).map(\.chip) == [.fromMe, .hasLink])
        chips.first { $0.chip == .fromMe }?.pressed()
        #expect(field.driver.reading.trimmed == "budget -has:link has:link")
        field.field.filters.performClick(nil)
        #expect(panel.chipRow == nil && field.focused)
        #expect(field.driver.reading.trimmed == "budget -has:link has:link")
        await open.close()
    }

    /// The focused, empty panel shows recent searches, recent conversations and keyboard hints.
    @Test func focusedEmptyPanelShowsRecentSearchesAndHints() async throws {
        let (open, field) = try await Self.launch(recents: ["budget", "from:me has:link"])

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

        #expect(!hidden)
        #expect(chips == nil)
        #expect(headers == [.recentSearches, .recentConversations])
        #expect(Array(rows.prefix(2)) == [.recentSearch("budget"), .recentSearch("from:me has:link")])
        #expect(rows.dropFirst(2).allSatisfy { if case .recentConversation = $0 { true } else { false } })
        #expect(clear == "Clear")
        #expect(hints == ["↑ ↓ Select"])
    }

    /// The production panel completes Mentions Me only when its account's answering engine supports it.
    @Test(arguments: [SearchEngineChoice.searchFile, .blindIndex])
    func theAnsweringEngineControlsTheMentionsCompletion(_ choice: SearchEngineChoice) async throws {
        let time = ManualTimeSource()
        let configuration = choice == .searchFile ? try SeamResultsPageWindowTests.launchEngines(time: time.timeSource) : nil
        let open = try await OpenWindow.launch(rooms: 2, time: time, search: configuration)
        await open.waitUntilOwned()
        let search = open.session.surface.messageSearch
        for _ in 0..<120 {
            if await search.answering == choice { break }
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
        }
        let field = open.window.searchField
        let capable = choice == .searchFile

        await Self.focus(open, field)
        await Self.type("mentions:", open, field)
        let values = field.driver.panel.rowViews.map(\.row)
        await open.close()

        #expect(values.contains(.value(.mentions, .me)) == capable)
    }

    /// Typing "Room" offers the query, the scoped query and matching conversations, the query selected with Slack's
    /// " — Search" after the typed text.
    @Test func typingShowsTheQueryRowsAndConversations() async throws {
        let (open, field) = try await Self.launch(rooms: 3)
        await Self.focus(open, field)

        await Self.type("Room", open, field)
        await open.scene.settle { field.driver.panel.headerViews.map(\.header) == [.conversations] }
        let panel = field.driver.panel
        let words = panel.rowViews.map { $0.words.stringValue }
        let headers = panel.headerViews.map(\.header)
        let selection = panel.selection
        let chips = panel.chipRow?.chipViews.count
        let completion = field.field.completion
        await open.close()

        #expect(completion == " — Search", "\(completion)")
        #expect(words.first == "Show results for: \u{2068}Room\u{2069}")
        #expect(words.dropFirst().first == "Find “\u{2068}Room\u{2069}” in \u{2068}Room 0\u{2069}", "\(words)")
        #expect(headers == [.conversations])
        #expect(chips == nil)
        #expect(words.dropFirst(2).sorted() == ["Room 0", "Room 1", "Room 2"], "\(words)")
        #expect(selection == .row(0))
    }

    @Test(arguments: [true, false])
    func aJumpOffersTheDraftInItsRoomWithoutRevealingItsContentsInSearch(resume: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        let window = try #require(open.window.window as? ShellWindow)
        let composer = try #require(open.window.pane.composer)
        let key = try #require(composer.draftKey)
        await open.scene.settle { composer.draftRestored }
        composer.textView.insertText("Unfinished proposal", replacementRange: composer.textView.selectedRange())
        composer.keepDraftNow()
        try await open.showRoomWithRows(open.rooms[1])
        await open.scene.settle { open.window.pane.composerSurface.draftCounts[key] != nil }
        #expect(window.shortcuts.perform("navigation.switcher"))
        await Self.typeWithoutRefocusing("Room 0", open, field)
        let match = try #require(field.driver.panel.rowViews.first)
        #expect(field.field.completion.hasSuffix(" — Open"))
        #expect(match.accessibilityLabel()?.contains("Draft") == true)
        #expect(match.accessibilityLabel()?.contains("proposal") == false)
        window.layoutIfNeeded()
        let button = try #require(match.inlineAction)
        #expect(!button.isHiddenOrHasHiddenAncestor)
        #expect(field.driver.panel.footer.instruction?.contains("Tab") == true)
        if resume {
            let centre = CGPoint(x: button.frame.midX, y: button.frame.midY)
            #expect(window.contentView?.hitTest(match.convert(centre, to: nil)) === button)
            button.performClick(nil)
        } else {
            await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
        }
        await open.scene.settle { open.session.shownRoom == open.rooms[0] && open.window.pane.composer?.draftRestored == true }
        if !resume {
            let surface = open.window.pane.composerSurface
            #expect(open.window.pane.composer?.textView.string == "")
            #expect(surface.noticeRow.sentence.stringValue.contains("Unfinished proposal"))
            surface.draftRetry.performClick(nil)
        }
        #expect(open.window.pane.composer?.textView.string == "Unfinished proposal")
        #expect(open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    enum WritingStart: CaseIterable { case duringLookup, duringOpening, afterOpening }

    @Test(arguments: ["Drafts", "Sent", "Threads", "Directories", "directory"])
    func theSwitcherOpensAPersonalPageWithoutSearchingItsName(_ name: String) async throws {
        let (open, field) = try await Self.launch(messages: 2)
        let window = try #require(open.window.window as? ShellWindow)
        let editor = try #require(open.window.pane.composer?.textView)
        editor.insertText("Morning plan", replacementRange: editor.selectedRange())
        try #require(window.shortcuts.perform("navigation.switcher"))
        let input = try #require(window.firstResponder as? NSTextView)
        input.insertText(name, replacementRange: input.selectedRange())
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        await field.driver.settled()
        await open.commandsSettled()
        switch name {
        case "Threads": #expect(open.window.threadsPage != nil)
        case "Directories", "directory": #expect(open.window.directoryPage != nil)
        default: #expect(open.window.draftsPage?.tab == (name == "Sent" ? .sent : .drafts))
        }
        #expect(field.driver.panel.isHidden && field.field.stringValue.isEmpty)
        open.window.perform(.back)
        await open.commandsSettled()
        #expect(open.window.pane.composer?.textView.string == "Morning plan")
        await open.close()
    }

    @Test func aRoomFoundAfterChoosingADraftCannotInheritTheNextWords() async throws {
        let drafts = try RoomId("!drafts:fabric.test")
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.join([SceneRoom(room: drafts, name: "Drafts")], in: account.key)
        }
        await open.openRoom(open.rooms[0])
        let field = open.window.searchField
        let host = try #require(open.window.window as? ShellWindow)
        try #require(host.shortcuts.perform("navigation.switcher"))
        let editor = try #require(host.firstResponder as? NSTextView)
        editor.insertText("Drafts", replacementRange: editor.selectedRange())
        let enter = try ComposerFocusRealWindowTests.key("\r", host, code: 36)
        host.sendEvent(enter)
        host.sendEvent(try ComposerFocusRealWindowTests.key("\u{F701}", host, modifiers: .function, code: 125))
        host.sendEvent(enter)
        editor.insertText("Friday", replacementRange: editor.selectedRange())
        await field.settled()
        await open.commandsSettled()
        #expect(open.session.shownRoom == open.rooms[0])
        #expect(field.field.stringValue == "Friday" && field.driver.panel.selection == .none)
        #expect(open.window.pane.composer?.textView.string == "")
        await open.close()
    }

    @Test(arguments: [false, true], [false, true])
    func theFirstArrowsAfterReturnBelongToDrafts(choicesReady: Bool, resume: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        let window = try #require(open.window.window as? ShellWindow)
        let keeper = try #require(open.window.draftKeeper)
        for room in open.rooms {
            let key = TimelineKey(account: open.account.key, room: room, thread: .main)
            try await keeper.save(DraftsNeverLostCompositionTests.document("Ready"), for: key)
        }
        try #require(window.shortcuts.perform("navigation.switcher"))
        let input = try #require(window.firstResponder as? NSTextView)
        input.insertText("Drafts", replacementRange: input.selectedRange())
        if choicesReady { await field.driver.settled() }
        let down = try ComposerFocusRealWindowTests.key("\u{F701}", window, modifiers: .function, code: 125)
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        window.sendEvent(down)
        window.sendEvent(down)
        if resume {
            window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
            window.sendEvent(try ComposerFocusRealWindowTests.key("?", window, code: 44))
        }
        await field.driver.settled()
        await open.commandsSettled()
        #expect(field.driver.panel.isHidden)
        if resume {
            let writer = try #require(open.window.pane.composer?.textView)
            #expect(window.firstResponder === writer && writer.string == "Ready?")
            // Keeping the same key down through the change of focus is not a Send.
            let held = try #require(NSEvent.keyEvent(
                with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
                context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: true, keyCode: 36))
            window.sendEvent(held)
            await open.commandsSettled()
            #expect(writer.string == "Ready?")
            for room in open.rooms {
                #expect(open.scene.transport.requests(.put, under: "/_matrix/client/v3/rooms/\(room.rawValue)/send/").isEmpty)
            }
        } else {
            let list = open.window.draftsPage?.drafts
            #expect(list?.table.selectedRow == 1)
            #expect(window.firstResponder === list?.table)
        }
        await open.close()
    }

    @Test(arguments: [true, false])
    func theFirstArrowForSentSkipsTheDayAndLeavesTheComposerAlone(choicesReady: Bool) async throws {
        let room = OpensAtFirstUnreadTests.room
        let recent = (1...18).map { index in
            SceneMessage.ownText("$lunch\(index):fabric.test", in: room, body: "Lunch \(index)", at: 1_700_000_100_000 + Int64(index))
        }
        let open = try await OpenWindow.launch(rooms: 2, messages: 2, extra: recent)
        try await open.showRoomWithRows(room)
        let field = open.window.searchField
        let window = try #require(open.window.window as? ShellWindow)
        let writer = try #require(open.window.pane.composer)
        writer.textView.insertText("Plan", replacementRange: writer.textView.selectedRange())
        writer.textView.setSelectedRange(NSRange(location: 1, length: 2))
        try #require(window.shortcuts.perform("navigation.switcher"))
        let input = try #require(window.firstResponder as? NSTextView)
        input.insertText("Sent", replacementRange: input.selectedRange())
        if choicesReady { await field.driver.settled() }
        window.sendEvent(try ComposerFocusRealWindowTests.key("\r", window, code: 36))
        window.sendEvent(try ComposerFocusRealWindowTests.key("\u{F701}", window, modifiers: .function, code: 125))
        await field.driver.settled()
        await open.commandsSettled()
        let list = open.window.draftsPage?.sent
        window.layoutIfNeeded()
        #expect(list?.table.selectedRow == 1)
        #expect(list?.table.visibleRect.minY == 0)
        #expect(window.firstResponder === list?.table)
        #expect(writer.textView.string == "Plan" && writer.textView.selectedRange() == NSRange(location: 1, length: 2))
        await open.close()
    }

    @Test(arguments: WritingStart.allCases, [false, true])
    func tabResumesAnUnfinishedLineOnlyInAnEmptyReply(start: WritingStart, resume: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        let first = try #require(open.window.pane.composer)
        await open.scene.settle { first.draftRestored }
        first.textView.insertText("Bring bags", replacementRange: first.textView.selectedRange())
        first.textView.setSelectedRange(NSRange(location: 6, length: 0))
        try await open.showRoomWithRows(open.rooms[1])
        let event = SceneMessage.text("$arrival:fabric.test", in: open.rooms[0], body: "How many?", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [event])

        try #require(shell.shortcuts.perform("navigation.switcher"))
        let query = try #require(shell.firstResponder as? NSTextView)
        query.insertText("Room 0", replacementRange: query.selectedRange())
        if start != .duringLookup { await field.driver.settled() }
        shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        if start == .afterOpening { await open.commandsSettled() }
        let tab = try ComposerFocusRealWindowTests.key("\t", shell, code: 48)
        if resume { shell.sendEvent(tab) }
        shell.sendEvent(try ComposerFocusRealWindowTests.key("4", shell, code: 21))
        shell.sendEvent(try ComposerFocusRealWindowTests.key(" ", shell, code: 49))
        await field.driver.settled()
        await open.commandsSettled()
        shell.sendEvent(tab)
        let editor = try #require(open.window.pane.composer?.textView)
        #expect(open.session.shownRoom == open.rooms[0])
        #expect(editor.string == (resume ? "Bring 4 bags" : "4 "))
        #expect(shell.firstResponder === editor)
        await open.close()
    }

    @Test(arguments: [false, true])
    func aMessageAlreadyUnderWayBeforeTheJumpDoesNotSendAnUnseenDraft(matchReady: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        let composer = try #require(open.window.pane.composer)
        await open.scene.settle { composer.draftRestored }
        let unfinished = "I need to check the budget first."
        composer.textView.insertText(unfinished, replacementRange: composer.textView.selectedRange())
        try await open.showRoomWithRows(open.rooms[1])

        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(shell.firstResponder as? NSTextView)
        editor.insertText("Room 0", replacementRange: editor.selectedRange())
        if matchReady { await field.driver.settled() }
        field.driver.confirm()
        let answer = "Meet at noon\nBy the front desk."
        for character in answer {
            if character == "\n" {
                shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, modifiers: .shift, code: 36))
            } else {
                shell.sendEvent(try ComposerFocusRealWindowTests.key(String(character), shell, code: 0))
            }
        }
        await field.driver.settled()
        await open.commandsSettled()
        let arriving = try #require(open.window.pane.composer)
        #expect(arriving.textView.string == answer)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: open.rooms[0]) { _ in true }
        #expect(sent?.content["body"] == "Meet at noon\nBy the front desk.")
        try await open.showRoomWithRows(open.rooms[1])
        try await open.showRoomWithRows(open.rooms[0])
        await open.scene.settle { open.window.pane.composer?.draftRestored == true }
        #expect(open.window.pane.composer?.textView.string == unfinished)
        await open.close()
    }

    @Test(arguments: ["At noon.", ""])
    func returnWhileTheConversationLoadsActsOnlyOnWordsTypedAfterTheJump(words: String) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        let original = try #require(open.window.pane.composer)
        await open.scene.settle { original.draftRestored }
        original.textView.insertText("Earlier note", replacementRange: original.textView.selectedRange())
        try await open.showRoomWithRows(open.rooms[1])
        let post = SceneMessage.text("$update:fabric.test", in: open.rooms[0], body: "When?", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [post])
        let picked = SearchConversation(room: open.rooms[0], name: "Room 0", mark: .privateRoom, line: .members(2),
                                        membership: .joined, encrypted: false)
        field.onOpenConversation(picked, words, false)
        try #require(shell.returningComposer != nil)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("\r", shell, code: 36))
        await open.commandsSettled()
        if !words.isEmpty {
            let sent = await ThreadComposerCompositionTests.outgoing(in: open, room: open.rooms[0]) { _ in true }
            #expect(sent?.content["body"] == "At noon.")
        } else {
            let sent = try await open.session.surface.echoes.echoes(in: open.rooms[0])
            #expect(sent.isEmpty)
            #expect(open.window.pane.composer?.textView.string == "")
            #expect(open.window.pane.composerSurface.noticeRow.sentence.stringValue.contains("Earlier note"))
        }
        await open.close()
    }

    @Test func leavingAnEditForTheResultsRestoresTheirQuery() async throws {
        let (open, field) = try await Self.launch(messages: 2)
        let search = try #require(open.window.search)
        await Self.focus(open, field)
        await Self.typeWithoutRefocusing("message", open, field)
        await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
        await open.scene.settle { search.isOpen && !search.page.cards.isEmpty }
        await Self.typeWithoutRefocusing("stationery", open, field)
        open.window.window?.makeFirstResponder(search.page.document)
        await open.scene.settled {}
        #expect(search.isOpen && search.page.model.text.text == "message")
        #expect(field.driver.panel.isHidden && field.field.stringValue == "message")
        await open.close()
    }

    /// Starting another jump on the results page must never append to the submitted query. Cancelling
    /// the jump leaves those results and their query intact, while choosing a room closes them.
    @Test func switcherWorksOverSearchResultsAndCanGiveTheQueryBack() async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 1)
        let window = try #require(open.window.window as? ShellWindow)
        let search = try #require(open.window.search)
        await Self.focus(open, field)
        await Self.typeWithoutRefocusing("message", open, field)
        await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
        await open.scene.settle { search.isOpen && !search.page.cards.isEmpty }
        for cancel in [true, false] {
            let jumped = window.shortcuts.perform("navigation.switcher")
            await field.driver.settled()
            #expect(jumped && field.driver.jumpsToConversations)
            #expect(field.field.stringValue.isEmpty)
            await Self.typeWithoutRefocusing("Room 1", open, field)
            #expect(field.field.completion.hasSuffix(" — Open"))
            if cancel {
                await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
                #expect(field.driver.panel.isHidden && search.isOpen)
                #expect(field.field.stringValue == "message")
                #expect(search.page.model.text.text == "message")
                window.makeFirstResponder(search.page.document)
            } else {
                await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
                await open.scene.settle { !search.isOpen && open.session.shownRoom == open.rooms[1] }
                #expect(!search.isOpen && open.session.shownRoom == open.rooms[1])
            }
        }
        await open.close()
    }

    @Test(arguments: [false, true])
    func cancellingAJumpResumesTheSearchDraftAndItsUndoHistory(overResults: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 1)
        let window = try #require(open.window.window as? ShellWindow)
        let search = try #require(open.window.search)
        await open.scene.settle { open.window.canPerform(.findInConversation) }
        open.window.perform(.findInConversation)
        let editor = try #require(field.field.currentEditor() as? NSTextView)
        editor.insertText("message", replacementRange: editor.selectedRange())
        await field.driver.settled()
        await open.scene.settled {}
        if overResults {
            await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
            await open.scene.settle { search.isOpen && !search.page.cards.isEmpty }
        }
        editor.breakUndoCoalescing()
        let initial = editor.string
        editor.insertText(" on Friday", replacementRange: editor.selectedRange())
        let draft = editor.string
        let selection = (draft as NSString).range(of: "Friday")
        editor.setSelectedRange(selection)
        for room in ["Room 1", "Room 2"] {
            #expect(window.shortcuts.perform("navigation.switcher"))
            #expect(editor.string.isEmpty)
            editor.insertText(room, replacementRange: editor.selectedRange())
        }
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)

        #expect(window.firstResponder === editor)
        #expect(editor.string == draft && editor.selectedRange() == selection)
        #expect(!field.driver.jumpsToConversations && search.isOpen == overResults)
        if editor.string == draft {
            editor.insertText("Tuesday", replacementRange: editor.selectedRange())
            #expect(editor.string == initial + " on Tuesday")
            let history = try #require(editor.undoManager)
            history.undo()
            #expect(editor.string == draft)
            history.undo()
            #expect(editor.string == initial)
        }
        await open.close()
    }

    @Test func dismissingSortLeavesTheResultsReadableAndTheCaretInPlace() async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        let page = try #require(open.window.search?.page)
        await Self.type("message", open, field)
        await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
        await open.scene.settle { !page.cards.isEmpty }
        let editor = try #require(field.field.currentEditor() as? NSTextView)
        let caret = NSRange(location: 4, length: 0)
        #expect(field.driver.panel.isHidden)

        editor.setSelectedRange(caret)
        let card = try #require(MenuCard.show(page.sortMenu(), from: page.view))

        #expect(field.driver.panel.isHidden)
        card.close(.cancelled)
        await field.driver.settled()
        #expect(field.driver.panel.isHidden && field.focused)
        #expect(field.field.currentEditor()?.selectedRange == caret)
        #expect(field.field.stringValue == "message")
        await open.close()
    }

    /// The local sidebar and in-memory recents are available before the directory can answer.
    @Test func openingTheSwitcherDoesNotShowAnEmptyFirstFrame() async throws {
        let (open, field) = try await Self.launch(recents: ["budget"])
        let window = try #require(open.window.window as? ShellWindow)
        let opened = window.shortcuts.perform("navigation.switcher")
        let first = field.driver.panel.rowViews.map { SearchPanelRowView.key(of: $0.row) }
        await field.driver.settled()
        let final = field.driver.panel.rowViews.map { SearchPanelRowView.key(of: $0.row) }
        await open.close()

        #expect(opened)
        #expect(first.count == 2 && first == final, "\(first) -> \(final)")
    }

    @Test(arguments: [false, true])
    func aCoveredRoomIsNotTheCurrentSearchScope(newMessage: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 1)
        let window = try #require(open.window.window as? ShellWindow)
        await open.scene.settled { open.window.perform(newMessage ? .newMessage : .activityInbox) }
        try #require(window.shortcuts.perform("navigation.switcher"))
        await Self.typeWithoutRefocusing("Room", open, field)
        let rows = field.driver.panel.content.rows
        #expect(rows.contains { if case .conversation = $0 { true } else { false } })
        #expect(!rows.contains { if case .queryIn = $0 { true } else { false } })
        await open.close()
    }

    @Test func cancellingAJumpKeepsTheSelectionInTheUnfinishedName() async throws {
        let (open, field) = try await Self.launch()
        let window = try #require(open.window.window as? ShellWindow)
        open.window.perform(.newMessage)
        let input = try #require(open.window.newMessage?.pane.field.input)
        let editor = try #require(input.currentEditor() as? NSTextView)
        editor.insertText("Iris", replacementRange: editor.selectedRange())
        editor.setSelectedRange(NSRange(location: 1, length: 2))
        try #require(window.shortcuts.perform("navigation.switcher"))
        await Self.typeWithoutRefocusing("Room", open, field)
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        #expect(window.firstResponder === input.currentEditor())
        window.sendEvent(try ComposerFocusRealWindowTests.key("ne", window))
        #expect(input.stringValue == "Ines")
        await open.close()
    }

    @Test func cancellingAJumpReturnsTheKeyboardToTheDraft() async throws {
        let (open, field) = try await Self.launch()
        let window = try #require(open.window.window as? ShellWindow)
        let composer = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(composer)
        let opened = window.shortcuts.perform("navigation.switcher")
        await Self.typeWithoutRefocusing("Room 1", open, field)
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        #expect(opened && field.driver.panel.isHidden)
        #expect(window.firstResponder === composer)
        #expect(field.field.stringValue.isEmpty)
        await open.close()
    }

    @Test(arguments: [true, false])
    func fillingTheSuggestedNameKeepsTheSwitcherOpen(tab: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 3)
        let window = try #require(open.window.window as? ShellWindow)
        let original = open.session.shownRoom
        let jumped = window.shortcuts.perform("navigation.switcher")
        #expect(jumped)
        let editor = try #require(window.firstResponder as? NSTextView)

        editor.insertText("Ro", replacementRange: editor.selectedRange())
        await field.driver.settled()
        await open.scene.settled {}
        let selector = tab ? #selector(NSResponder.insertTab(_:)) : #selector(NSResponder.moveRight(_:))
        guard case .conversation(let target, _)? = field.driver.panel.content.rows.first else {
            Issue.record("Expected a suggested conversation")
            await open.close()
            return
        }
        editor.setSelectedRange(NSRange(location: 1, length: 0))

        #expect(!field.driver.command(selector))
        editor.setSelectedRange(NSRange(location: 0, length: 2))
        #expect(!field.driver.command(selector))
        editor.setSelectedRange(NSRange(location: 2, length: 0))
        let filled = await Self.key(selector, open, field)
        #expect(filled && window.firstResponder === editor && !field.driver.panel.isHidden)
        #expect(field.field.stringValue == target.name)
        #expect(editor.selectedRange() == NSRange(location: target.name.utf16.count, length: 0))
        #expect(open.session.shownRoom == original)
        #expect(!field.driver.command(selector))
        let history = try #require(editor.undoManager)
        let undone = editor.tryToPerform(NSSelectorFromString("undo:"), with: nil)
        #expect(undone)
        #expect(field.field.stringValue == "Ro")
        let redone = editor.tryToPerform(NSSelectorFromString("redo:"), with: nil)
        #expect(redone)
        #expect(field.field.stringValue == target.name)
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        #expect(!history.canUndo)
        await open.close()
    }

    @Test func jumpingBeyondTheSidebarPageRevealsTheChosenConversation() async throws {
        let room = try RoomId("!later:fabric.test")
        let open = try await OpenWindow.launch(rooms: 260) { scene, account in
            try await scene.join([SceneRoom(room: room, name: "Zebra dispatch")], in: account.key)
        }
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let window = try #require(open.window.window as? ShellWindow)
        let field = open.window.searchField
        let list = open.session.list
        #expect(!list.displayed.contains { $0.id == room })
        _ = window.shortcuts.perform("navigation.switcher")
        await Self.typeWithoutRefocusing("Zebra dispatch", open, field)
        field.driver.confirm()
        await open.scene.settle { open.session.shownRoom == room }
        _ = await open.scene.rest()
        #expect(list.room(atRow: list.table.selectedRow) == room)
        #expect(list.readingOffset(of: room) != nil)
        await open.close()
    }

    /// The switcher can prepare the highlighted room without leaving the draft. When the local
    /// page is ready, Return must not draw a new header over an empty transcript.
    @Test func returningOnASettledConversationDrawsItsMessagesImmediately() async throws {
        let (open, field) = try await Self.launch(rooms: 7, messages: 4)
        let window = try #require(open.window.window as? ShellWindow)
        let last = try EventId("$m6-3:fabric.test")
        let opened = window.shortcuts.perform("navigation.switcher")
        await Self.typeWithoutRefocusing("Room 6", open, field)
        _ = await open.scene.rest()
        let stayed = open.session.shownRoom == open.rooms[0]

        field.driver.confirm()
        let jumped = open.session.shownRoom == open.rooms[6]
        let showingLast = open.window.timeline.displayed.contains { $0.shownEvent == last }
        await open.close()

        #expect(opened && stayed && jumped)
        #expect(showingLast)
    }

    /// The switcher is one temporary step. An immediate Back must not
    /// consume the conversation before the one that opened it.
    @Test func reversingAJumpBeforeTheResultArrivesKeepsTheCurrentConversation() async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[1])
        let current = try #require(open.window.pane.composer)
        await open.scene.settle { current.draftRestored }
        try #require(shell.makeFirstResponder(current.textView))
        current.textView.insertText("There at six", replacementRange: current.textView.selectedRange())
        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(shell.firstResponder as? NSTextView)
        editor.insertText("Room 2", replacementRange: editor.selectedRange())
        field.driver.confirm()
        open.window.perform(.back)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("!", shell, code: 18))
        await field.driver.settled()
        await open.commandsSettled()

        #expect(open.session.shownRoom == open.rooms[1])
        #expect(shell.firstResponder === current.textView)
        #expect(current.textView.string == "There at six!")
        #expect(field.driver.panel.isHidden)
        open.window.perform(.back)
        await open.commandsSettled()
        #expect(open.session.shownRoom == open.rooms[0])
        await open.close()
    }

    @Test func backDuringTypeAheadKeepsOnlyTheNewMessageInTheIntendedRoom() async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        let keeper = try #require(open.window.draftKeeper)
        try await open.showRoomWithRows(open.rooms[1])
        let writer = try #require(open.window.pane.composer)
        await open.scene.settle { writer.draftRestored }
        try #require(shell.makeFirstResponder(writer.textView))
        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(shell.firstResponder as? NSTextView)
        editor.insertText("Room 2", replacementRange: editor.selectedRange())
        field.driver.confirm()
        editor.insertText("The flyers are ready.", replacementRange: editor.selectedRange())
        open.window.perform(.back)
        shell.sendEvent(try ComposerFocusRealWindowTests.key("a", shell, code: 0))
        await field.driver.settled()
        await open.commandsSettled()
        await open.scene.settled {}

        #expect(open.session.shownRoom == open.rooms[1])
        #expect(writer.textView.string == "a")
        let listed = try await keeper.drafts(of: open.account.key)
        #expect(listed.contains { $0.key.room == open.rooms[2] })
        try await open.showRoomWithRows(open.rooms[2])
        await open.scene.settle { open.window.pane.composer?.draftRestored == true }
        #expect(open.window.pane.composer?.textView.string == "The flyers are ready.")
        await open.close()
    }

    /// Starting a jump after selecting an unread conversation should work even
    /// when the local page for that conversation is still being read.
    @Test func aSlowSidebarChoiceCannotCancelTheNextJump() async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 3)
        let shell = try #require(open.window.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[1])
        let post = SceneMessage.text("$inbound:fabric.test", in: open.rooms[0], body: "Over here", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [post])
        open.session.openFromConversationList(open.rooms[0], origin: .pointer)
        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(shell.firstResponder as? NSTextView)
        editor.insertText("Room 2", replacementRange: editor.selectedRange())
        await open.commandsSettled()
        await field.driver.settled()
        #expect(shell.firstResponder === editor && editor.string == "Room 2")
        #expect(field.driver.jumpsToConversations)
        await open.close()
    }

    /// A commit between the last letter and Return invalidates the suggested page.
    @Test func aMessageArrivingUnderTheSwitcherIsInTheFirstConversationPage() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 3)
        await open.waitUntilOwned()
        open.session.open(open.rooms[1], origin: .keyboard)
        await open.scene.settle { open.session.shownRoom == open.rooms[1] }
        let field = open.window.searchField
        let window = try #require(open.window.window as? ShellWindow)
        let opened = window.shortcuts.perform("navigation.switcher")
        await Self.typeWithoutRefocusing("Room 0", open, field)
        _ = await open.scene.rest()
        let post = SceneMessage.text("$latest:fabric.test", in: open.rooms[0], body: "Added while typing", at: 1_700_000_200_000)
        let latest = try EventId("$latest:fabric.test")
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [post])

        field.driver.confirm()
        await open.scene.settle { open.session.shownRoom == open.rooms[0] && open.window.timeline.displayed.contains { $0.shownEvent != nil } }
        let included = open.window.timeline.displayed.contains { $0.shownEvent == latest }
        await open.close()

        #expect(opened)
        #expect(included)
    }

    /// A keystroke overlapping the next local read cannot turn the start of a message into a longer search.
    @Test func returnImmediatelyAcceptsAStillHighlightedRoom() async throws {
        let (open, field) = try await Self.launch(rooms: 3)
        let window = try #require(open.window.window as? ShellWindow)
        let jumped = window.shortcuts.perform("navigation.switcher")
        #expect(jumped)
        await Self.typeWithoutRefocusing("Ro", open, field)
        let panel = field.driver.panel
        guard case .conversation(let match, _)? = panel.content.rows.first else {
            Issue.record("Expected a highlighted room")
            await open.close()
            return
        }
        let editor = try #require(window.firstResponder as? NSTextView)

        editor.insertText("o", replacementRange: editor.selectedRange())

        #expect(field.field.stringValue == "Roo")
        field.driver.confirm()
        #expect(panel.isHidden && window.firstResponder !== editor)
        await field.driver.settled()
        await open.scene.settled {}
        #expect(open.session.shownRoom == match.room)
        await open.close()
    }

    @Test func aFastReturnOnASpaceBrowsesItsChildrenWithoutOpeningAChat() async throws {
        let open = try await OpenWindow.launch(rooms: 4, messages: 1, space: "Work", spaceChildren: [0, 1])
        let field = open.window.searchField
        let shell = try #require(open.window.window as? ShellWindow)
        try await open.showRoomWithRows(open.rooms[0])
        let writer = try #require(open.window.pane.composer?.textView)
        #expect(shell.makeFirstResponder(writer))
        open.scene.transport.answer(
            .get, "/_matrix/client/v1/rooms/!space:fabric.test/hierarchy", status: 200, body: SpaceListNamesAndRowsTests.hierarchy())
        var prepared: [RoomId] = []
        field.driver.feeds.prepareJump = { prepared.append($0) }
        #expect(shell.shortcuts.perform("navigation.switcher"))
        field.field.stringValue = "Work"
        let editor = try #require(shell.firstResponder as? NSTextView)
        editor.setSelectedRange(NSRange(location: 4, length: 0))
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        field.driver.confirm()
        await field.driver.settled()
        _ = await open.scene.rest()
        let page = open.window.spaceBrowserPage
        #expect(page?.spaceName == "Work")
        #expect(page?.model.state.children.isEmpty == false)
        #expect(open.session.shownRoom == open.rooms[0])
        #expect(!prepared.contains { $0.rawValue == SpaceListNamesAndRowsTests.space })
        page?.close?()
        #expect(shell.firstResponder === writer)
        await open.close()
    }

    /// Paste and press Return in the same turn of the event loop, before any lookup can finish.
    @Test func aFastReturnInTheSwitcherOpensTheMatchUnlessCancelled() async throws {
        let (open, field) = try await Self.launch(rooms: 3)
        let window = try #require(open.window.window as? ShellWindow)
        let search = try #require(open.window.search)
        for cancel in [true, false] {
            let opened = window.shortcuts.perform("navigation.switcher")
            #expect(opened)
            field.field.stringValue = "Room 1"
            let editor = try #require(window.firstResponder as? NSTextView)
            editor.setSelectedRange(NSRange(location: 6, length: 0))
            field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
            field.driver.confirm()
            if cancel {
                let closed = field.driver.escape()
                #expect(closed)
            }
            await field.driver.settled()
            // A cold jump reads the destination before swapping editors.
            await open.commandsSettled()
            let target = open.rooms[cancel ? 0 : 1]
            #expect(!search.isOpen && open.session.shownRoom == target)
        }
        await open.close()
    }

    /// These keys arrive during the same turn as Return. Editing the first word
    /// must leave the switcher looking up only the submitted name.
    @Test func correctingTextWhileJumpingEditsOnlyTheIncomingMessage() async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 3)
        let shell = try #require(open.window.window as? ShellWindow)
        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(shell.firstResponder as? NSTextView)
        editor.insertText("Room 1", replacementRange: editor.selectedRange())
        field.driver.confirm()
        editor.insertText("Do we need tw?", replacementRange: editor.selectedRange())
        editor.moveLeft(nil)
        editor.insertText("o more", replacementRange: editor.selectedRange())
        let interim = field.driver.reading.text
        let shown = field.field.editor.submittedLength
        await field.driver.settled()
        await open.commandsSettled()
        let arrived = open.session.shownRoom
        let message = open.window.pane.composer?.textView.string
        await open.close()
        #expect(interim == "Room 1")
        #expect(shown == interim.utf16.count && field.field.editor.submittedLength == nil)
        #expect(arrived == open.rooms[1])
        #expect(message == "Do we need two more?")
    }

    /// ⌘K jumps to a conversation (B-132): with a conversation named from the typed text, it leads the rows above the
    /// search rows, as Slack's flyout lists it, holds the selection with "— Open" completing the field, and Return opens
    /// it; ⌘F's panel for the same text keeps "Search for" first. Fails if ⌘K leaves "Search for" selected, so Return
    /// runs a message search instead of opening the conversation, or if ⌘F's panel starts jumping too.
    @Test func commandKSelectsTheMatchingConversationAndReturnOpensIt() async throws {
        let (open, field) = try await Self.launch(rooms: 3)
        let window = try #require(open.window.window as? ShellWindow)
        let panel = field.driver.panel
        let selectedRow = { () -> SearchPanelRow? in
            guard case .row(let index) = panel.selection, panel.content.rows.indices.contains(index) else { return nil }
            return panel.content.rows[index]
        }

        let jumped = window.shortcuts.perform("navigation.switcher")
        await field.driver.settled()
        await open.scene.settled {}
        await Self.typeWithoutRefocusing("Room", open, field)
        await open.scene.settle { panel.content.rows.contains { if case .conversation = $0 { true } else { false } } }
        let stillJumping = field.driver.jumpsToConversations
        let firstConversation = panel.content.rows.firstIndex { if case .conversation = $0 { true } else { false } }
        let jumpSelection = panel.selection
        let jumpRow = selectedRow()
        let completion = field.field.completion
        await Self.key(#selector(NSResponder.moveDown(_:)), open, field)
        let downRow = selectedRow()
        let completionBelow = field.field.completion
        await Self.key(#selector(NSResponder.moveUp(_:)), open, field)
        await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
        let target: RoomId? = if case .conversation(let conversation, _)? = jumpRow { conversation.room } else { nil }
        await open.scene.settle { target != nil && open.session.shownRoom == target }
        let shown = open.session.shownRoom
        let searched = open.window.search?.isOpen == true
        await Self.focus(open, field)
        await Self.type("Room", open, field)
        await open.scene.settle { panel.headerViews.map(\.header) == [.conversations] }
        let findRow = selectedRow()
        await open.close()

        #expect(jumped && stillJumping)
        #expect(firstConversation == 0 && jumpSelection == .row(0), "\(String(describing: jumpRow))")
        #expect(target != nil, "⌘K selected \(String(describing: jumpRow)), not a conversation")
        #expect(completion.hasSuffix(" — Open") && completionBelow.hasSuffix(" — Open"))
        if case .conversation(let next, _) = downRow {
            #expect(next.room != target)
        } else {
            Issue.record("Down left the room matches")
        }
        #expect(shown == target)
        #expect(!searched)
        #expect(findRow == .query("Room"))
    }

    /// Typing and receiving new matches update the rows beneath the editor without folding the field
    /// back into the toolbar between answers.
    @Test func theEditorStaysExpandedWhileSuggestionsChange() async throws {
        let (open, field) = try await Self.launch()
        await Self.focus(open, field)
        let expanded = field.field.frame
        field.field.postsFrameChangedNotifications = true
        var frames: [CGRect] = []
        let observation = NotificationObservation(center: .default, names: [NSView.frameDidChangeNotification], object: field.field, delivery: .duringPost) {
            frames.append(field.field.frame)
        }

        await Self.typeWithoutRefocusing("st", open, field)
        await Self.typeWithoutRefocusing("stu", open, field)
        observation.cancel()
        let stillEditing = field.focused && field.field.frame == expanded
        await open.close()

        #expect(stillEditing)
        #expect(frames.allSatisfy { $0 == expanded }, "Editor moved through \(frames) while typing")
    }

    /// The field and the panel are one surface, as Slack's field grows into its panel (`search/005` to `search/008`):
    /// focused, the field widens and draws as the panel's first row (no fill of its own), inside the panel's frame, and
    /// the panel is the field and 12 pt each side, at most 720 pt, but 4 pt clear of Forward and Help where the toolbar
    /// leaves less room (the owner's report of 2026-11-23); closed by Escape, the field is the band's again at its own
    /// width. Fails if the panel hangs under the field, runs under Help or over Forward, or the field keeps the row's look
    /// after.
    @Test func fieldAndPanelAreOneSurface() async throws {
        let (open, field) = try await Self.launch()
        let band = field.field
        let restingWidth = band.frame.width

        await Self.focus(open, field)
        let panel = field.driver.panel
        let host = open.window.shell.field
        let fieldFrame = band.convert(band.bounds, to: host)
        let help = open.window.toolbar.band.help
        let helpFrame = help.convert(help.bounds, to: host)
        let forward = try #require(field.band?.titleControls.dropFirst().first)
        let forwardFrame = forward.convert(forward.bounds, to: host)
        let shown = (band.drawsAsPanelRow, panel.frame, host.bounds.width)
        let editorSize = (band.currentEditor() as? NSTextView)?.font?.pointSize
        let editorKeptFocus = field.focused && open.window.window?.firstResponder === band.currentEditor()
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        let closed = (band.drawsAsPanelRow, band.frame.width, panel.isHidden)
        await open.close()

        #expect(shown.0)
        #expect(editorKeptFocus)
        #expect(shown.1.contains(fieldFrame), "panel \(shown.1), field \(fieldFrame)")
        #expect(editorSize == 15)
        #expect(fieldFrame.minY >= shown.1.minY && fieldFrame.maxY <= shown.1.minY + 44, "the editor sits inside the first row")
        let leading = max(fieldFrame.minX - 12, forwardFrame.maxX + 4)
        let trailing = min(fieldFrame.maxX + 12, helpFrame.minX - 4, leading + 720, shown.2 - 8)
        #expect(abs(shown.1.minX - leading) < 1 && abs(shown.1.maxX - trailing) < 1, "\(shown.1), field \(fieldFrame), forward \(forwardFrame)")
        #expect(shown.1.maxX <= helpFrame.minX, "Help would draw over the panel: \(shown.1) \(helpFrame)")
        #expect(closed.0 == false && closed.1 == restingWidth && closed.2, "\(closed) resting \(restingWidth)")
    }

    /// O6: a recent search runs again (the field shows it, the results open) and becomes the newest; its cross removes
    /// one, Clear removes the rest. Fails if choosing it only fills the field, or the cross or Clear leaves it listed.
    @Test func recentSearchRunsAgainAndCanBeRemoved() async throws {
        let (open, field) = try await Self.launch(messages: 1, recents: ["Room", "message", "budget"])
        await Self.focus(open, field)
        await open.scene.settle { field.driver.panel.rowViews.count >= 3 }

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

        #expect(ran.0 == "message" && ran.1 && ran.2 == "message", "\(ran)")
        #expect(afterRun == ["message", "Room", "budget"])
        #expect(afterRemove == ["message", "Room"])
        #expect(afterClear == [])
        #expect(!headers.contains(.recentSearches))
    }

    /// Person and conversation modifiers complete while the date and attachment syntax stays in the query.
    @Test func completionFollowsPeopleAndConversationModifiers() async throws {
        let (open, field) = try await Self.launch(rooms: 2)
        await Self.focus(open, field)

        await Self.type("from:", open, field)
        let from = field.driver.panel.rowViews.map(\.row)
        await Self.type("in:Room", open, field)
        await open.scene.settle { field.driver.panel.rowViews.count == 2 }
        let inRows = field.driver.panel.rowViews.map { $0.words.stringValue.replacingOccurrences(of: "#", with: "") }.sorted()
        await Self.type("before:", open, field)
        let dates = field.driver.panel.rowViews.map(\.row)
        await Self.type("budget has:im", open, field)
        let has = field.driver.panel.rowViews.map(\.row)
        await Self.key(#selector(NSResponder.insertTab(_:)), open, field)
        let completed = field.field.stringValue
        await open.close()

        #expect(from == [.value(.from, .me)])
        #expect(inRows == ["Room 0", "Room 1"])
        #expect(dates == [.query("before:")])
        #expect(has == [.query("budget has:im")])
        #expect(completed == "budget has:im")
    }

    /// S7, S8, S9: one line each, in the catalogue's words. Fails if a sentence changes or rows show beside it.
    @Test func oneLineRowsSayWhatIsWrong() async throws {
        let (open, field) = try await Self.launch()
        await Self.focus(open, field)
        var shown: [[String]] = []

        for text in ["budget to:", "bu*", "from:zzzz"] {
            await Self.type(text, open, field)
            shown.append(Self.words(of: field.driver.panel))
        }
        await open.close()

        #expect(
            shown == [
                ["Fabric has no to:. Use with: or mentions:"], ["Type at least 3 letters before *"], ["No person named “\u{2068}zzzz\u{2069}”"],
            ])
    }

    /// Return submits the search. Escape cancels an edit over its results,
    /// and a second Escape leaves the results.
    @Test func keyboardCompletesRunsAndEscapes() async throws {
        let (open, field) = try await Self.launch(messages: 1)
        await Self.focus(open, field)

        await Self.type("message fr", open, field)
        let tab = await Self.key(#selector(NSResponder.insertTab(_:)), open, field)
        let afterTab = field.field.stringValue
        await Self.type("let me", open, field)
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

        #expect(tab)
        #expect(afterTab == "message from:")
        #expect(searched == "let me")
        #expect(afterFirst == ("let me", true, true))
        #expect(afterSecond == ("", false))
    }

    /// A second Return enters the results for a preview, just like Down.
    /// It neither resubmits the query nor commits the conversation.
    @Test(arguments: [false, true])
    func downOrReturnAfterSubmissionPreviewsTheFirstResult(again: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        await Self.focus(open, field)
        await Self.type("message", open, field)
        await Self.key(#selector(NSResponder.insertNewline(_:)), open, field)
        let search = try #require(open.window.search)
        let page = search.page
        await open.scene.settle { search.isOpen && !page.cards.isEmpty && field.driver.panel.isHidden }
        let first = try #require(page.cards.first?.result.record.event)

        let selector = again ? #selector(NSResponder.insertNewline(_:)) : #selector(NSResponder.moveDown(_:))
        let taken = await Self.key(selector, open, field)
        #expect(search.isOpen)
        let keyboard = open.window.window?.firstResponder
        let chosen = page.chosen
        await open.close()

        #expect(taken)
        #expect(keyboard === page.document)
        #expect(chosen == first)
    }

    /// The owner's report of 2026-11-23 ("the search bar at the top always sits above everything"): the open panel meets
    /// none of the toolbar's back, forward and Help controls, at the smallest window and at 1200 x 800. Fails if the
    /// panel's 12 pt margin runs over a control where the band leaves the field less room (at 620 pt it ran 5 pt under
    /// Help, at 1200 pt 1.5 pt over Forward).
    @Test(arguments: [CGSize(width: 620, height: 480), CGSize(width: 1200, height: 800)])
    func theOpenPanelMeetsNoToolbarControl(size: CGSize) async throws {
        let (open, field) = try await Self.launch(rooms: 3)
        let window = try #require(open.window.window)
        SearchWindowTests.resize(window, to: NSSize(width: size.width, height: size.height))
        await open.scene.settled {}
        await Self.focus(open, field)

        await Self.type("Room", open, field)
        await open.scene.settle { !field.driver.panel.isHidden }
        let panel = field.driver.panel.convert(field.driver.panel.bounds, to: nil)
        let controls = (field.band?.titleControls ?? []).filter { !$0.isHiddenOrHasHiddenAncestor }.map { $0.convert($0.bounds, to: nil) }
        await open.close()

        #expect(controls.count == 4)
        #expect(!panel.isEmpty)
        #expect(controls.allSatisfy { !$0.intersects(panel) }, "panel \(panel), controls \(controls)")
    }

    @Test(arguments: [false, true], [false, true])
    func findDuringTheDirectoryReadBelongsToTheRoomJustChosen(submit: Bool, startingUp: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        if !startingUp { await open.scene.settle { open.window.canPerform(.findInConversation) } }
        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(shell.firstResponder as? NSTextView)
        editor.insertText("Room 1", replacementRange: editor.selectedRange())
        field.driver.confirm()
        try #require(shell.shortcuts.perform("window.findInConversation"))
        shell.sendEvent(try ComposerFocusRealWindowTests.key("rota", shell))
        if submit { field.driver.confirm() }
        await field.driver.settled()
        await open.commandsSettled()
        #expect(open.session.shownRoom == open.rooms[1])
        #expect(field.field.stringValue == "in:\"\u{2003}Room 1\" rota")
        #expect(open.window.pane.composer?.textView.string == "")
        #expect((open.window.search?.isOpen == true) == submit)
        #expect(field.focused && shell.firstResponder === field.field.currentEditor())
        #expect(try await open.session.surface.echoes.echoes(in: open.rooms[1]).isEmpty)
        await open.close()
    }

    @Test(arguments: [false, true])
    func aCancelledOrUnmatchedFindCannotBecomeAMessage(cancel: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        let writer = try #require(open.window.pane.composer)
        await open.scene.settle { writer.draftRestored }
        writer.textView.insertText("Opening at nine.", replacementRange: writer.textView.selectedRange())
        var kept = false
        field.driver.feeds.keepMessage = { _, _ in kept = true }
        try #require(shell.shortcuts.perform("navigation.switcher"))
        let editor = try #require(field.field.currentEditor() as? NSTextView)
        editor.insertText(cancel ? "Room 1" : "No such room", replacementRange: editor.selectedRange())
        field.driver.confirm()
        try #require(shell.shortcuts.perform("window.findInConversation"))
        editor.insertText("Room 1 rota", replacementRange: editor.selectedRange())
        if cancel { _ = field.driver.escape() } else { field.driver.confirm() }
        await field.driver.settled()
        await open.commandsSettled()
        #expect(open.session.shownRoom == open.rooms[0])
        #expect(!kept && writer.textView.string == "Opening at nine.")
        #expect(open.window.search?.isOpen != true)
        if !cancel { #expect(field.focused && field.field.stringValue == "Room 1 rota") }
        await open.close()
    }

    @Test(arguments: [false, true])
    func findImmediatelyAfterAConfirmedJumpCannotSendTheQuery(asSwitcher: Bool) async throws {
        let (open, field) = try await Self.launch(rooms: 3, messages: 2)
        let shell = try #require(open.window.window as? ShellWindow)
        try #require(shell.shortcuts.perform("navigation.switcher"))
        await Self.typeWithoutRefocusing("Room 1", open, field)
        let post = SceneMessage.text("$update:fabric.test", in: open.rooms[1], body: "Find the lamp", at: 1_700_000_400_000)
        try await OpensAtFirstUnreadTests.commitUnread(in: open, messages: [post])
        field.driver.confirm()
        if asSwitcher { try #require(shell.shortcuts.perform("navigation.switcher")) }
        else { open.window.perform(.findInConversation) }
        await open.commandsSettled()
        shell.sendEvent(try ComposerFocusRealWindowTests.key("lamp", shell))
        await field.driver.settled()
        let query = field.field.stringValue
        let focused = field.focused && shell.firstResponder === field.field.currentEditor()
        let draft = open.window.pane.composer?.textView.string
        let room = open.session.shownRoom
        await open.close()

        #expect(focused && draft == "")
        #expect(room == open.rooms[1])
        #expect(query == (asSwitcher ? "lamp" : "in:\"\u{2003}Room 1\" lamp"))
    }

    /// Find writes the open conversation at the start of the field and places the caret after it.
    @Test func findInConversationWritesInClause() async throws {
        let (open, field) = try await Self.launch(messages: 1)
        await open.scene.settle { open.window.canPerform(.findInConversation) }

        open.window.perform(.findInConversation)
        await field.driver.settled()
        let text = field.field.stringValue
        let caret = (open.window.window?.firstResponder as? NSTextView)?.selectedRange().location
        let placeholder = field.field.placeholderString
        await open.close()

        #expect(text == "in:\"\u{2003}Room 0\" ", "\(text)")
        #expect(caret == 13, "\(String(describing: caret))")
        #expect(placeholder == "Search \u{2068}fabric.test\u{2069}")
    }

    @Test func escapeResumesWritingAndRepeatingFindRecallsWordsOnlyInThatConversation() async throws {
        let (open, field) = try await Self.launch(rooms: 2, messages: 1)
        await open.scene.settle { open.window.canPerform(.findInConversation) }
        let window = try #require(open.window.window)
        let editor = try #require(open.window.pane.composer?.textView)
        window.makeFirstResponder(editor)
        editor.insertText("review the proof", replacementRange: NSRange(location: 0, length: 0))
        editor.setSelectedRange(NSRange(location: 11, length: 5))
        open.window.perform(.findInConversation)
        let fieldEditor = try #require(field.field.currentEditor() as? NSTextView)
        fieldEditor.insertText("room", replacementRange: fieldEditor.selectedRange())
        await field.driver.settled()

        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        let state = (window.firstResponder === editor, field.field.stringValue, field.driver.panel.isHidden)
        (window.firstResponder as? NSTextView)?.insertText("draft", replacementRange: NSRange(location: NSNotFound, length: 0))
        let written = editor.string
        open.window.perform(.findInConversation)
        let again = try #require(field.field.currentEditor() as? NSTextView)
        #expect((again.string as NSString).substring(with: again.selectedRange()) == "room")
        again.insertText("desk", replacementRange: again.selectedRange())
        await Self.key(#selector(NSResponder.cancelOperation(_:)), open, field)
        let other = try #require(open.rooms.first { $0 != open.session.shownRoom })
        await open.scene.settled { open.session.show(other, anchor: .liveEnd, thread: .main) }
        open.window.perform(.findInConversation)
        #expect(!field.field.stringValue.contains("desk"))
        await open.close()

        #expect(state.0 && state.1.isEmpty && state.2)
        #expect(written == "review the draft")
    }

    /// Repeating Find replaces the previous words. Selection follows the visible room name even though
    /// the submitted query uses an ID, and neither a person nor a trailing date is selected.
    @Test func repeatedFindSelectsWordsBetweenFilters() async throws {
        let (open, field) = try await Self.launch(messages: 1)
        await open.scene.settle { open.window.canPerform(.findInConversation) }
        let window = try #require(open.window.window as? ShellWindow)
        #expect(window.shortcuts.perform("navigation.switcher"))
        await Self.typeWithoutRefocusing("from:me \"final 📚\" notes after:2026-01-01", open, field)
        open.window.perform(.findInConversation)
        await field.driver.settled()
        let editor = try #require(field.field.currentEditor() as? NSTextView)
        #expect(!field.driver.jumpsToConversations)
        #expect((editor.string as NSString).substring(with: editor.selectedRange()) == "\"final 📚\" notes")
        editor.insertText("lunch", replacementRange: editor.selectedRange())
        await field.driver.settled()
        #expect(field.field.stringValue == "in:\"\u{2003}Room 0\" from:me lunch after:2026-01-01")
        await open.close()
    }

    /// With only modifiers left, typing a word needs its own space after the last filter.
    @Test func findWithOnlyFiltersLeavesRoomForWords() async throws {
        let (open, field) = try await Self.launch(messages: 1)
        await Self.focus(open, field)
        await Self.typeWithoutRefocusing("from:me", open, field)
        open.window.perform(.findInConversation)
        await field.driver.settled()
        let editor = try #require(field.field.currentEditor() as? NSTextView)
        editor.insertText("proofs", replacementRange: editor.selectedRange())
        #expect(field.field.stringValue == "in:\"\u{2003}Room 0\" from:me proofs")
        await open.close()
    }

    /// The pointer over a row selects it and opens nothing: the conversation shown, the field's text and the results stay.
    /// Fails if hovering a row acts on it.
    @Test func hoveringARowNeverOpensIt() async throws {
        let (open, field) = try await Self.launch(rooms: 3)
        await Self.focus(open, field)
        await Self.type("Room", open, field)
        await open.scene.settle { field.driver.panel.rowViews.count == 5 }
        let panel = field.driver.panel
        let target = panel.rowViews[4]
        var point = target.convert(CGPoint(x: target.bounds.midX, y: target.bounds.midY), to: nil)

        panel.hover.pointerSource = { point }
        panel.hover.recompute(.move)
        await open.scene.settled {}
        let selection = panel.selection
        field.driver.move(by: -1)
        panel.hover.recompute()
        panel.hover.recompute(.move)
        #expect(panel.selection == .row(3))
        point.x += 3
        panel.hover.recompute(.move)
        #expect(panel.selection == .row(4))
        let shown = open.session.shownRoom
        let text = field.field.stringValue
        let searched = open.window.search?.isOpen == true
        await open.close()

        #expect(selection == .row(4))
        #expect(shown == open.rooms[0])
        #expect(text == "Room")
        #expect(!searched)
    }

    /// The focused, empty panel opens on its first row, in Slack's grey with the Enter keycap, and ↓ moves both.
    /// Fails if the panel opens with nothing selected or the keycap stays on the first row.
    @Test func theEmptyPanelOpensOnItsFirstRowWithTheEnterKeycap() async throws {
        let (open, field) = try await Self.launch(recents: ["budget"])
        await Self.focus(open, field)
        let panel = field.driver.panel
        await open.scene.settle { panel.rowViews.count >= 2 }
        let opened = (panel.selection, panel.rowViews.map(\.showsEnterKeycap))

        await Self.key(#selector(NSResponder.moveDown(_:)), open, field)
        let moved = (panel.selection, panel.rowViews.map(\.showsEnterKeycap), panel.rowViews.map(\.soft))
        await open.close()

        #expect(opened.0 == .row(0))
        #expect(opened.1.prefix(2) == [true, false])
        #expect(moved.0 == .row(1))
        #expect(moved.1.prefix(2) == [false, true])
        #expect(moved.2.allSatisfy { $0 })
    }

    /// No part of the panel takes the first click that only brings Fabric forward: rows, the cross and Clear. Fails
    /// if any of them answers `acceptsFirstMouse` with true.
    @Test func theFirstClickThatBringsFabricForwardDoesNothing() async throws {
        let (open, field) = try await Self.launch(recents: ["budget"])
        await Self.focus(open, field)
        let panel = field.driver.panel
        await open.scene.settle { panel.rowViews.contains { $0.row == .recentSearch("budget") } }
        let recent = try #require(panel.rowViews.firstIndex { $0.row == .recentSearch("budget") })
        panel.select(.row(recent), byPointer: true)

        let rows = panel.rowViews
        let remove = rows.map(\.remove).filter { !$0.isHidden }
        let clear = panel.headerViews.compactMap(\.clearLink)
        let parts = (rows as [NSView]) + remove + clear
        let taking = parts.filter { $0.acceptsFirstMouse(for: nil) }.map { String(describing: Swift.type(of: $0)) }
        let hits = panel.rowViews.compactMap { row in row.hitTest(CGPoint(x: row.frame.minX + 40, y: row.frame.minY + 10)) }
        await open.close()

        #expect(rows.count >= 2 && remove.count == 1 && clear.count == 1)
        #expect(taking.isEmpty, "\(taking)")
        #expect(hits.allSatisfy { !$0.acceptsFirstMouse(for: nil) })
    }

    /// VoiceOver reads the panel as a list: each row with its kind.
    /// Fails if the panel stops being a list or a row reads without its kind.
    @Test func voiceOverReadsThePanelAsAListOfKinds() async throws {
        let (open, field) = try await Self.launch(rooms: 2, recents: ["budget"])
        await Self.focus(open, field)
        await open.scene.settle { field.driver.panel.headerViews.count == 2 }
        let panel = field.driver.panel
        let empty = panel.accessibilityRole()
        let emptyKinds = panel.rowViews.map { $0.accessibilityRoleDescription() ?? "" }

        await Self.type("Room", open, field)
        await open.scene.settle { panel.headerViews.map(\.header) == [.conversations] }
        let typedKinds = panel.rowViews.map { $0.accessibilityRoleDescription() ?? "" }
        let roles = Set(panel.rowViews.map { $0.accessibilityRole() })
        await open.close()

        #expect(empty == .list)
        #expect(emptyKinds.first == "recent search")
        #expect(emptyKinds.dropFirst().allSatisfy { $0 == "conversation" })
        #expect(typedKinds == ["search", "search", "conversation", "conversation"], "\(typedKinds)")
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
    /// the ones before each directory answer and the final directory answer, shows the room in the same window rectangle.
    @Test func matchingConversationStaysVisibleFromTheFirstTypedFrame() async throws {
        let (open, field) = try await Self.launch(rooms: 1, recents: ["budget"])
        await Self.focus(open, field)
        let panel = field.driver.panel
        let room = try #require(field.driver.inputs.recentConversations.first)
        var frames: [CGRect?] = []
        var hasRecents: [Bool] = []
        var query: [String?] = []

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
        await open.close()

        let first = try #require(frames.first.flatMap { $0 }, "the first typed frame lost the matching room")
        #expect(frames.allSatisfy { $0 == first }, "the room disappeared or moved in the window: \(frames)")
        #expect(hasRecents.allSatisfy { !$0 })
        #expect(query == ["R", "Ro", "Roo", "Room"].map { "Show results for: \u{2068}\($0)\u{2069}" })
    }

    /// Lens's recording of 2026-12-04 (one frame of an empty panel after the typed text was cleared): clearing the field
    /// shows the recent conversations in its first frame, before the empty field's answer comes, and the same rows after
    /// it, also when the panel opened on typed text and never showed the empty field. Fails if only the empty field's
    /// answer reads the recent conversations, so the cleared panel waits for a new read.
    @Test func clearingTheFieldShowsTheRecentConversationsAtOnce() async throws {
        let (open, field) = try await Self.launch(rooms: 2)
        let panel = field.driver.panel
        await Self.type("Room", open, field)
        let recent = field.driver.inputs.recentConversations.map(\.room)

        field.field.stringValue = ""
        field.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: field.field))
        let cleared = panel.headerViews.map(\.header)
        let clearedRows = panel.rowViews.count
        await field.driver.settled()
        await open.scene.settled {}
        let answered = panel.headerViews.map(\.header)
        await open.close()

        #expect(!recent.isEmpty)
        #expect(cleared.contains(.recentConversations), "the cleared panel showed \(cleared)")
        #expect(clearedRows > 0)
        #expect(answered == cleared)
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
        let (open, field) = try await Self.launch(rooms: 3)
        await Self.focus(open, field)
        let panel = field.driver.panel
        await Self.type("Roo", open, field)
        await open.scene.settle { panel.headerViews.map(\.header).contains(.conversations) }
        let answeredRoo = NewPanelFrame(panel)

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
        let (open, field) = try await Self.launch(rooms: 2, messages: 1)
        await Self.focus(open, field)

        field.field.stringValue = "message"
        _ = field.field.sendAction(field.field.action, to: field.field.target)
        await field.driver.settled()
        await open.scene.settled {}
        let query = open.window.search?.page.model.text.text
        await open.close()

        #expect(query == "message")
    }

    /// Opening search through the window shows the suggestions that support the active account.
    @Test func openingSearchShowsTheWindowSuggestions() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        let field = open.window.searchField

        await Self.focus(open, field)
        let visible = !field.driver.panel.isHiddenOrHasHiddenAncestor
        let chips = field.driver.panel.chipRow?.chipViews.map(\.chip)
        let instances = open.window.shell.field.subviews.filter { $0 is SearchPanelView }.count
        await open.close()

        #expect(visible)
        #expect(chips == nil)
        #expect(instances == 1)
    }

    /// Sign Out… takes the account's recent searches of the new panel with it, at once: a person's searches never stay
    /// in the window after they signed out (a privacy fault). Fails if the signed-out account's searches are still kept
    /// once the sign-in shows.
    @Test func signingOutLeavesNoRecentSearchInTheWindow() async throws {
        let open = try await OpenWindow.launch(rooms: 1)
        open.scene.transport.answer(.post, "/_matrix/client/v3/logout", status: 200, body: "{}")
        let field = open.window.searchField
        let account = open.account.key
        let recents = try #require(field.driver.feeds.recents, "the window gives the panel the account's recent searches")
        await recents.remember("salary review")
        let before = await recents.recent()
        let leave = try #require(open.window.processParts?.leaveAccount)

        let left = await open.scene.settled { await leave(account, .signOut) }
        await open.scene.settle { open.composition.signIn != nil }
        await open.scene.settled {}
        let after = await recents.recent()
        let kept = await field.driver.feeds.recents?.recent() ?? []
        await open.close()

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
        let (open, field) = try await Self.launch()
        let stranger = try UserId("@someone:fabric.test")
        let photoText = "mxc:" + "//fabric.test/someone"
        let photo = try MxcUri(photoText)
        open.scene.transport.answer(
            .post, "/_matrix/client/v3/user_directory/search", status: 200,
            body: #"{"limited":false,"results":[{"user_id":"@someone:fabric.test","display_name":"Someone Else","avatar_url":""# + photoText + #""}]}"#)
        await Self.focus(open, field)
        let people = try #require(field.driver.people)

        await Self.type("someone", open, field)
        let before = Self.visibleFrame(.query, in: field.driver.panel)
        await open.scene.time.advance(by: .seconds(1))
        await people.settled()
        await open.scene.settled {}
        let listed: [SearchPerson] = field.driver.panel.rowViews.compactMap {
            if case .person(let person, _) = $0.row { person } else { nil }
        }
        let after = Self.visibleFrame(.query, in: field.driver.panel)
        await open.close()

        #expect(listed.map(\.user) == [stranger])
        #expect(listed.first?.photo == photo)
        #expect(before != nil && before == after, "adding the homeserver's people moved the first row: \(String(describing: before)) to \(String(describing: after))")
    }
}
