import AppKit
import FabricAppRole
import FabricCore
import FabricNotify
import FabricPresentation
import FabricSearch
import FabricPlatform
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// The results page in the app's window over the account's message search through the seam (`SeamResultsSource`,
/// `docs/research/search-spec-proposal.md#the-search-engine-contract`), once per engine choice: a query typed into the toolbar's field and confirmed with
/// Return lists the store's matching messages as the page's rows, and the sort menu, the toggles and the popovers
/// offer only what the engine answering honours.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SeamResultsPageWindowTests {
    /// The live file supplies the window's spelling correction and the link runs the original query once chosen.
    @Test func aSpellingCorrectionFromTheFileCanBeUndoneInTheWindow() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let event = try EventId("$observing:example.org")
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(time: time.timeSource)
        let open = try await OpenWindow.launch(
            rooms: 1, extra: [.text(event.rawValue, in: room, body: "the observatory opens tonight", at: 1_700_000_100_000)], time: time,
            search: engines
        ) { scene, _ in
            scene.parts.searchResultsPage = true
            scene.parts.searchPanel = .ordered
        }
        await open.waitUntilOwned()
        let messages = open.session.surface.messageSearch
        for _ in 0..<120 {
            if await messages.answering == .searchFile { break }
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
        }
        let answering = await messages.answering
        let search = try #require(open.window.search)
        let page = try #require(search.page)

        // Act
        await open.scene.settled { search.search(for: "obsevatory") }
        await open.scene.settle { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        let cards = page.cards.map(\.result.record.event)
        let explanation = page.correction.accessibilityLabel()
        let action = page.correctionAction.accessibilityLabel()
        let actionRole = page.correctionAction.accessibilityRole()
        await open.scene.settled { page.correctionAction.performClick(nil) }
        await open.scene.settle { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        let asTyped = page.model.text.text
        let empty = page.cards.isEmpty
        let linkWent = page.correctionAction.isHidden
        await open.close()

        // Assert
        #expect(answering == .searchFile)
        #expect(cards == [event])
        #expect(explanation?.contains("Showing results for") == true && explanation?.contains("observatory") == true)
        #expect(action?.contains("obsevatory") == true && actionRole == .link)
        #expect(asTyped == "obsevatory")
        #expect(empty && linkWent)
    }

    /// With the suite variable set to the earlier engine, the rows are the newest 30 of the 80 messages the store holds that
    /// say "message", newest first, every one of them a message of the two rooms; Newest is the only order offered,
    /// since today's engine neither ranks nor reads back. Only the conversation scope is offered.
    /// Mistake: the page left on today's results card, a page of another source, or an order offered that the engine
    /// cannot honour.
    @Test func todaysEngineListsTheStoresMessagesThroughTheSeam() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(override: "blind-index", time: time.timeSource)
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time, search: engines) { scene, _ in
            scene.parts.searchResultsPage = true
        }
        let controller = open.window

        // Act
        let page = try await Self.search("message", in: open)
        let events = page.cards.map(\.result.record.event)
        let sent = page.cards.map(\.result.record.sent)
        let sorts = page.model.sorts
        let answering = await open.session.surface.messageSearch.answering
        let filters = await controller.seamResultsSource(of: open.session).filters()
        await open.close()

        // Assert
        #expect(controller.search?.page === page)
        #expect(answering == .blindIndex)
        #expect(events.count == 30)
        #expect(Set(events).count == 30)
        #expect(events.allSatisfy { $0.rawValue.hasPrefix("$m") })
        #expect(sent == sent.sorted(by: >))
        #expect(sorts == [.newest])
        #expect(filters == SearchHonouredFilters(toggles: [], facets: [.conversations]))
    }

    /// Both engines find the word inside a private encrypted room with no address, even when another room has the same
    /// name and also contains the word. The title, chip, field and panel name the room, and coverage counts this room.
    @Test(arguments: [SearchEngineChoice.blindIndex, .searchFile])
    func anAliaslessPrivateConversationKeepsItsScopeAndName(_ engine: SearchEngineChoice) async throws {
        // Arrange
        let room = try RoomId("!alpha18:example.org")
        let other = try RoomId("!beta22:example.org")
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(override: engine == .blindIndex ? "blind-index" : nil, time: time.timeSource)
        let open = try await OpenWindow.launch(rooms: 0, time: time, search: engines) { scene, account in
            scene.parts.searchResultsPage = true
            scene.parts.searchPanel = .ordered
            try await Self.seedPrivateConversations(room, other: other, in: scene, account: account.key)
        }
        await open.waitUntilOwned()
        let search = open.session.surface.messageSearch
        for _ in 0..<120 {
            if await search.answering == engine { break }
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
        }
        let answering = await search.answering
        await open.openRoom(room)
        await open.scene.settle { open.session.list.displayed.contains { $0.id == room } }
        let controller = open.window
        let field = controller.searchField

        // Act
        await SearchPanelWindowTests.focus(open, field)
        await open.scene.settled { SearchWindowTests.type("lantern", into: field) }
        let panelRow = field.driver.panel.rowViews.first { if case .queryIn = $0.row { true } else { false } }
        let panelWords = panelRow?.words.stringValue
        let panelClause = panelRow?.trailing.stringValue
        let panelGlyph = panelRow?.conversationGlyph
        let query = "lantern in:\(room.rawValue)"
        await open.scene.settled {
            field.show(text: "in:\(room.rawValue)")
            SearchWindowTests.type("lantern " + field.field.stringValue, into: field)
            field.driver.confirm()
        }
        let page = try #require(controller.search?.page)
        await open.scene.settle { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        let title = page.titleLabel.stringValue
        let chip = page.chips.first { $0.role == .in }
        let fieldWords = field.field.stringValue
        let cards = page.cards.map(\.result.record.room)
        let executed = page.model.text.text
        let coverage = page.note.accessibilityLabel() ?? ""
        await open.close()

        // Assert
        #expect(answering == engine)
        #expect(executed == query)
        #expect(cards == [room])
        #expect(title.contains("Sealed Planning") && title.contains("\u{FFFC}") && !title.contains(room.rawValue))
        #expect(chip?.words.contains("Sealed Planning") == true)
        #expect(chip?.symbol == .lock)
        #expect(fieldWords.contains("Sealed Planning") && !fieldWords.contains(room.rawValue))
        #expect(fieldWords.contains("\u{2003}"))
        #expect(panelWords?.contains("Sealed Planning") == true)
        #expect(panelClause == "in:Sealed Planning")
        #expect(panelGlyph == .lock)
        #expect(coverage.contains("1 conversation") && !coverage.contains("2 conversations"))
    }

    /// A direct room names the person and shows their avatar. A saved room ID is also projected before VoiceOver
    /// reads the recent search, including an ID whose name is no longer known.
    @Test func aDirectScopeAndAnEarlierSearchNamePeopleInsteadOfRoomIDs() async throws {
        // Arrange
        let direct = try RoomId("!dm405:example.org")
        let unknown = try RoomId("!old903:example.org")
        let knownQuery = "lantern in:\(direct.rawValue)"
        let oldQuery = "budget in:\(unknown.rawValue)"
        let open = try await OpenWindow.launch(rooms: 0, time: ManualTimeSource()) { scene, account in
            scene.parts.searchResultsPage = true
            scene.parts.searchPanel = .ordered
            try await scene.join([SceneRoom(room: direct, name: "")], in: account.key)
            try await scene.name(AppScene.alice, "Alice Liddell", in: direct, of: account.key)
            try await scene.syncGlobalAccountData(type: "m.direct", content: #"{"\#(AppScene.alice.rawValue)":["\#(direct.rawValue)"]}"#, in: account.key)
        }
        let field = open.window.searchField
        field.driver.feeds.recents = InMemoryRecentSearches([knownQuery, oldQuery])
        await open.openRoom(direct)
        await open.scene.settle { open.session.list.displayed.contains { $0.id == direct } }

        // Act
        await SearchPanelWindowTests.focus(open, field)
        let rows = field.driver.panel.rowViews
        let person = rows.first { $0.row == .recentSearch(knownQuery) }
        let retired = rows.first { $0.row == .recentSearch(oldQuery) }
        let personWords = person?.accessibilityLabel()
        let retiredWords = retired?.accessibilityLabel()
        let picture = person?.conversationAvatar
        await open.close()

        // Assert
        #expect(personWords?.contains("Alice Liddell") == true)
        #expect(personWords?.contains(direct.rawValue) == false)
        #expect(picture == .defaultAvatar(userID: AppScene.alice))
        #expect(retiredWords?.contains("a conversation") == true)
        #expect(retiredWords?.contains(unknown.rawValue) == false)
    }

    /// The real search file finds the older of two name-only messages. The production window names that fallback
    /// below the filter row, with the inside-ledger message absent.
    @Test func olderNameMatchesShowTheNoteInTheProductionWindow() async throws {
        // Arrange
        let room = try RoomId("!mentions-search-window:example.org")
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(override: "search-file", time: time.timeSource)
        let start: Int64 = 1_700_000_200_000
        let body = "Could Jordan help with the launch?"
        let older = SceneMessage.text("$older-name:example.org", in: room, body: body, at: start)
        let inside = SceneMessage.text("$inside-name:example.org", in: room, body: body, at: start + 20)
        let open = try await OpenWindow.launch(rooms: 0, time: time, search: engines) { scene, account in
            scene.parts.searchResultsPage = true
            try await scene.join([SceneRoom(room: room, name: "Mentions")], in: account.key)
            try await scene.name(account.userId, "Jordan", in: room, of: account.key)
            try await scene.sync([older, inside], in: account.key)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                let roomNid = try txn.intern(room)
                try txn.execute(SearchWindowMentionLedger.fill, Parameters(roomNid, start + 10), effect: .bookkeeping)
            }
        }
        await open.waitUntilOwned()
        let search = open.session.surface.messageSearch
        for _ in 0..<120 {
            if await search.answering == .searchFile { break }
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
        }
        let engine = await search.answering

        // Act
        let field = open.window.searchField
        await open.scene.settled {
            SearchWindowTests.type("mentions:me", into: field)
            _ = field.control(field.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        let page = try #require(open.window.search?.page)
        await open.scene.settle { if case .shown = page.model.state { true } else { false } }
        page.refresh()
        let shown = page.cards.map(\.result.record.event.rawValue)
        let note = page.olderMentionNote.isHidden ? nil : page.olderMentionNote.stringValue
        await open.close()

        // Assert
        #expect(engine == .searchFile)
        #expect(shown == [older.id])
        #expect(note == "Older results are matched by your name.")
    }

    /// Two invite-only encrypted, addressless rooms share a name and match. Each also holds a message with no text.
    private static func seedPrivateConversations(_ room: RoomId, other: RoomId, in scene: AppScene, account: AccountKey) async throws {
        let state = [
            SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#),
            SceneState(type: "m.room.join_rules", content: #"{"join_rule":"invite"}"#),
        ]
        try await scene.join([room, other].map { SceneRoom(room: $0, name: "Sealed Planning", state: state) }, in: account)
        let messages = [room, other].enumerated().flatMap { index, room in
            [
                SceneMessage.text("$lantern\(index):example.org", in: room, body: "lantern", at: 1_700_000_200_000),
                SceneMessage(room: room, id: "$missing\(index):example.org", type: "m.room.message", content: #"{"msgtype":"m.text"}"#,
                             timestamp: 1_700_000_220_000),
            ]
        }
        try await scene.sync(messages, in: account)
    }

    /// Going somewhere leaves the new page as it leaves today's results (`SearchGivesWayCompositionTests`): a conversation
    /// chosen in the list takes the page out of the window and empties the field, and Back shows the same page again with
    /// its text and scroll.
    /// Mistake: the page left in the window after navigating, the field keeping the query, or Back building a new page
    /// (text or scroll lost).
    @Test func choosingAConversationLeavesThePageAndBackReturnsIt() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: ManualTimeSource()) { scene, _ in
            scene.parts.searchResultsPage = true
        }
        let controller = open.window
        let window = try #require(controller.window)
        SearchWindowTests.resize(window, to: NSSize(width: 1440, height: 900))
        let content = try #require(window.contentView)
        await open.scene.settled { open.session.show(open.rooms[0], anchor: .liveEnd, thread: .main) }
        let page = try await Self.search("message", in: open)
        let search = try #require(controller.search)
        page.scrollOffset = CGPoint(x: 0, y: 240)
        let scrolled = page.scrollOffset
        let row = try #require(open.session.list.rows.firstIndex { $0.item?.id == open.rooms[1] })

        // Act
        await open.scene.settled { open.session.list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        await open.scene.settle { !search.isOpen && open.session.shownRoom == open.rooms[1] }
        let left = (open: search.isOpen, inWindow: page.view.isDescendant(of: content), text: controller.searchField.field.stringValue)
        await open.scene.settled { controller.perform(.back) }
        let back = (
            open: search.isOpen, same: search.page === page, inWindow: page.view.isDescendant(of: content),
            text: controller.searchField.field.stringValue, scroll: page.scrollOffset
        )
        await open.close()

        // Assert
        #expect(!left.open)
        #expect(!left.inWindow)
        #expect(left.text.isEmpty)
        #expect(back.open)
        #expect(back.same)
        #expect(back.inWindow)
        #expect(back.text == "message")
        #expect(back.scroll == scrolled)
    }

    /// Today's engine cannot take `has:file` and knows no message kinds, so the Files kind lists the hits whose stored
    /// message is a file, under the file's own name, and no text message that says the same word.
    /// Mistake: Files empty on today's engine (a kind offered that lists nothing), or a text message listed as a file.
    @Test func todaysEngineListsFilesByTheirStoredMessage() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let notes = SearchNavigationTests.photoNotes()
        let words = SceneMessage.text("$words:fabric.test", in: room, body: "photo notes later", at: 1_700_000_095_000)
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, extra: [notes, words], time: ManualTimeSource()) { scene, _ in
            scene.parts.searchResultsPage = true
        }
        let source = open.window.seamResultsSource(of: open.session)

        // Act
        let page = try await source.page(SearchPageRequest(text: "photo", kind: .files, sort: .newest))
        await open.close()

        // Assert
        let files = page.items.compactMap { item -> SearchFileHit? in
            guard case .file(let hit) = item else {
                return nil
            }
            return hit
        }
        #expect(files.map { $0.event } == [try EventId("$notes:fabric.test")])
        #expect(files.map { $0.file } == [SearchAttachment(name: "photo-notes.pdf", kind: .document)])
        #expect(files.count == page.items.count)
    }

    /// With the default app composition, the gate turns once the move writes the account into the file.
    /// The file answers the same typed query with the words marked as the file graded them,
    /// and Most Relevant, Newest and Oldest offered. Both the suggestions panel and the results page offer
    /// Mentions Me once the gate turns. The move rests a second before each step on the test's clock.
    /// Mistake: the window still asking today's engine with the switch on, the file's spans dropped, or the sorts of
    /// today's engine offered over the file.
    @Test func theDefaultAppSearchesTheFileOnceTheMoveEnds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(time: time.timeSource)
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time, search: engines) { scene, _ in
            scene.parts.searchResultsPage = true
            scene.parts.searchPanel = .ordered
        }
        await open.waitUntilOwned()
        let search = open.session.surface.messageSearch
        var seconds = 0
        while await search.answering != .searchFile, seconds < 120 {
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
            seconds += 1
        }
        let turned = await search.answering

        // Act
        let field = open.window.searchField
        await SearchPanelWindowTests.focus(open, field)
        let panelVisible = !field.driver.panel.isHidden
        let suggestionChips = field.driver.panel.chipRow?.chipViews.map(\.chip) ?? []

        let page = try await Self.search("message", in: open)
        let events = page.cards.map(\.result.record.event)
        let marked = page.cards.allSatisfy { !$0.result.matches.isEmpty }
        let sorts = page.model.sorts
        let filters = await open.window.seamResultsSource(of: open.session).filters()
        let chips = page.chips.map(\.role)
        await open.close()

        // Assert
        #expect(AppLaunchOptions.production.searchEngine == .searchFile)
        #expect(turned == .searchFile)
        #expect(panelVisible)
        #expect(suggestionChips.contains(.fromMe))
        #expect(suggestionChips.contains(.mentionsMe))
        #expect(chips.contains(.toggle(.hasLink)))
        #expect(chips.contains(.toggle(.mentionsMe)))
        #expect(events.count == 30)
        #expect(Set(events).count == 30)
        #expect(events.allSatisfy { $0.rawValue.hasPrefix("$m") })
        #expect(marked)
        #expect(sorts == [.relevance, .newest, .oldest])
        #expect(filters == SearchHonouredFilters(toggles: [.mentionsMe, .hasLink, .inThread, .lastSevenDays], facets: [.people, .conversations]))
    }

    /// The app's window shows the results page through the seam; a test composition keeps today's results unless it
    /// turns the page on.
    /// Mistake: the app left on today's results card, or every test window moved to the page at once.
    @Test func theAppsWindowShowsThePageAndATestCompositionDoesNot() throws {
        // Arrange
        let time = ManualTimeSource().timeSource
        let paths = FabricPaths(root: try TestScratch.newFolder(named: "results-page"))

        // Act
        let app = InterfaceParts.production(recording: LoggedLaunchRecording(), frames: DisplayLinkFrames(), time: time, devices: .silent, paths: paths)
        let test = try AppScene().parts

        // Assert
        #expect(app.searchResultsPage)
        #expect(!test.searchResultsPage)
    }

    /// Uses the app's production engine wiring with the suite's isolated root and a quiet presenter.
    static func launchEngines(override: String? = nil, time: TimeSource) throws -> MessageSearchEngines {
        let library = try AppLaunchRefusalTests.Library.make()
        let bundle = try AppLaunchRefusalTests.bundle(suite: "gui", build: String(repeating: "a", count: 32))
        var environment = ["FABRIC_DATA_ROOT": library.own.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": "search-window"]
        environment[SearchEngineChoice.variable] = override
        let options = try AppLaunchOptions.read(
            bundle: bundle, arguments: ["Fabric", AppLaunchOptions.noAgentRegistration], environment: environment, locations: library.locations)
        return try AppSystem.production(options: options, bundle: bundle, presenter: QuietPresenter(), time: time).search
    }

    /// Types `query` into `open`'s toolbar field, confirms it with Return, and waits for the page to list its first 30
    /// rows.
    static func search(_ query: String, in open: OpenWindow) async throws -> SearchResultsPageController {
        let controller = open.window
        let field = controller.searchField
        await open.scene.settled {
            SearchWindowTests.type(query, into: field)
            _ = field.control(field.field, textView: NSTextView(), doCommandBy: #selector(NSResponder.insertNewline(_:)))
        }
        let search = try #require(controller.search)
        await open.scene.settle { search.page?.cards.count == 30 && search.page?.model.sorts.isEmpty == false }
        return try #require(search.page)
    }
}

/// Fills the Mentions tab's ledger past the old name-only fixture, without indexing any of the synthetic IDs.
private enum SearchWindowMentionLedger: StoreStatement {
    /// A full ledger with the given room and oldest timestamp.
    case fill

    /// The room and the first timestamp.
    typealias Bindings = Parameters<RoomNid, Int64>

    /// Creates one highlight per timestamp, starting at the fixture's supplied floor.
    var sql: StaticString {
        """
        WITH RECURSIVE entries(n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM entries WHERE n < 4999)
        INSERT INTO notify_history (room_nid, event_id, thread_kind, kind, origin_ts)
        SELECT ?1, '$older-ledger-' || n || ':example.org', 1, 1, ?2 + n FROM entries
        """
    }

    /// The notification ledger's tables.
    var module: SchemaModuleID { .notify }
}
