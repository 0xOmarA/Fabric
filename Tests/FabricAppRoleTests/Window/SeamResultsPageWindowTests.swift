import AppKit
import FabricAPI
import FabricAppRole
import FabricComponents
import FabricCore
import FabricNotify
import FabricPresentation
import FabricSearch
import FabricPlatform
import FabricStore
import FabricSync
import FabricTestDoubles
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
    /// The page kept for Forward must catch up with messages received and removed while reading the conversation.
    @Test(arguments: [false, true])
    func returningToResultsPicksUpChangesWhileAway(removing: Bool) async throws {
        let room = try RoomId("!room0:fabric.test")
        let note = SceneMessage.text("$proof:fabric.test", in: room, body: "cordovan envelope", at: 1_700_000_300_000)
        let open = try await OpenWindow.launch(rooms: 1, messages: 2, extra: removing ? [note] : [])
        try await open.showRoomWithRows(room)
        let search = try #require(open.window.search)
        await open.scene.settled { search.search(for: "cordovan") }
        await open.scene.settle { if case .shown = search.page.model.state { true } else { false } }
        search.page.refresh()
        let before = search.page.cards.count
        await open.scene.settled { open.window.perform(.back) }
        let left = !search.isOpen

        let arrival = #"{"event_id":"$proof:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000300000,"content":{"msgtype":"m.text","body":"cordovan envelope"}}"#
        PinsTabCompositionTests.sync([removing ? PinsTabCompositionTests.redaction(of: note.id) : arrival], in: open)
        let event = try EventId(note.id)
        await open.scene.settle { open.window.timeline.displayed.contains { $0.id == .item(.event(event)) } != removing }
        if removing { await open.scene.settle { search.page.cards.isEmpty } }
        await open.scene.settled { open.window.perform(.forward) }
        await open.scene.settle { search.page.cards.isEmpty == removing }
        let reopened = search.isOpen
        let after = search.page.cards.map(\.result.record.event.rawValue)
        await open.close()

        #expect(before == (removing ? 1 : 0))
        #expect(left && reopened)
        #expect(after == (removing ? [] : [note.id]))
    }

    /// The live file supplies the window's spelling correction and the link runs the original query once chosen.
    @Test func aSpellingCorrectionFromTheFileCanBeUndoneInTheWindow() async throws {
        let room = try RoomId("!room0:fabric.test")
        let event = try EventId("$observing:example.org")
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(time: time.timeSource)
        let open = try await OpenWindow.launch(
            rooms: 1, extra: [.text(event.rawValue, in: room, body: "the observatory opens tonight", at: 1_700_000_100_000)], time: time,
            search: engines, attention: .standIn(SuiteAttention(.idle)))
        await open.waitUntilOwned()
        let messages = open.session.surface.messageSearch
        for _ in 0..<120 {
            if await messages.answering == .searchFile { break }
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
        }
        let answering = await messages.answering
        let search = try #require(open.window.search)
        let page = search.page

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

        #expect(answering == .searchFile)
        #expect(cards == [event])
        #expect(explanation?.contains("Showing results for") == true && explanation?.contains("observatory") == true)
        #expect(action?.contains("obsevatory") == true && actionRole == .link)
        #expect(asTyped == "obsevatory")
        #expect(empty && linkWent)
    }

    @Test func whenTheFileIsUnavailableTheWindowShowsTheNewestThirtyMatches() async throws {
        let time = ManualTimeSource()
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time, search: nil)
        let controller = open.window

        let page = try await Self.search("message", in: open)
        let events = page.cards.map(\.result.record.event)
        let sent = page.cards.map(\.result.record.sent)
        let count = page.countLine.stringValue
        let sorts = page.model.sorts
        let answering = await open.session.surface.messageSearch.answering
        let filters = await controller.seamResultsSource(of: open.session).filters()
        await open.close()

        #expect(controller.search?.page === page)
        #expect(answering == .blindIndex)
        #expect(events.count == 30)
        #expect(Set(events).count == 30)
        #expect(count == "\u{2068}30\u{2069}+ results")
        #expect(events.allSatisfy { $0.rawValue.hasPrefix("$m") })
        #expect(sent == sent.sorted(by: >))
        #expect(sorts == [.newest])
        #expect(filters == SearchHonouredFilters(toggles: [], facets: [.conversations]))
    }

    /// The real search file finds the older of two name-only messages. The production window names that fallback
    /// below the filter row, with the inside-ledger message absent.
    @Test func olderNameMatchesShowTheNoteInTheProductionWindow() async throws {
        let room = try RoomId("!mentions-search-window:example.org")
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(time: time.timeSource)
        let start: Int64 = 1_700_000_200_000
        let body = "Could Jordan help with the launch?"
        let older = SceneMessage.text("$older-name:example.org", in: room, body: body, at: start)
        let inside = SceneMessage.text("$inside-name:example.org", in: room, body: body, at: start + 20)
        let open = try await OpenWindow.launch(rooms: 0, time: time, search: engines, attention: .standIn(SuiteAttention(.idle))) { scene, account in
            try await scene.join([SceneRoom(room: room, name: "Mentions")], in: account.key)
            try await scene.name(account.userId, "Jordan", in: room, of: account.key)
            try await scene.sync([older, inside], in: account.key)
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                let roomNid = try txn.intern(room)
                try txn.execute(searchWindowMentionLedger, Parameters(roomNid, start + 10), effect: .bookkeeping)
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

        #expect(engine == .searchFile)
        #expect(shown == [older.id])
        #expect(note == "Older results are matched by your name.")
    }

    /// A conversation chosen in the list takes the page out of the window and empties the field. Back shows the same
    /// page again with its text and scroll.
    /// Mistake: the page left in the window after navigating, the field keeping the query, or Back building a new page
    /// (text or scroll lost).
    @Test func choosingAConversationLeavesThePageAndBackReturnsIt() async throws {
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: ManualTimeSource())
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

        await open.scene.settled { open.session.list.table.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false) }
        await open.scene.settle { !search.isOpen && open.session.shownRoom == open.rooms[1] }
        let left = (open: search.isOpen, inWindow: page.view.isDescendant(of: content), text: controller.searchField.field.stringValue)
        await open.scene.settled { controller.perform(.back) }
        let back = (
            open: search.isOpen, same: search.page === page, inWindow: page.view.isDescendant(of: content),
            text: controller.searchField.field.stringValue, scroll: page.scrollOffset
        )
        await open.close()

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
        let room = try RoomId("!room0:fabric.test")
        let notes = SearchNavigationTests.photoNotes()
        let words = SceneMessage.text("$words:fabric.test", in: room, body: "photo notes later", at: 1_700_000_095_000)
        let open = try await OpenWindow.launch(rooms: 1, messages: 3, extra: [notes, words], time: ManualTimeSource())
        let source = open.window.seamResultsSource(of: open.session)

        let page = try await source.page(SearchPageRequest(text: "photo", kind: .files, sort: .newest))
        await open.close()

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
    /// The input source stays idle so the move can write during the test's manual clock advances.
    /// C-358: the toolbar offers matching names and queries. The results page exposes the file engine's complete
    /// facet bar and sorts once the move finishes.
    @Test func theDefaultAppOffersFacetsOnResultsAfterTheMoveEnds() async throws {
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(time: time.timeSource)
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time, search: engines, attention: .standIn(SuiteAttention(.idle)))
        open.scene.transport.answer(.post, "/_matrix/client/v3/user_directory/search", status: 200, body: #"{"limited":false,"results":[]}"#)
        await open.waitUntilOwned()
        let search = open.session.surface.messageSearch
        var seconds = 0
        while await search.answering != .searchFile, seconds < 120 {
            await time.advance(by: .seconds(1))
            await open.scene.settled {}
            seconds += 1
        }
        let turned = await search.answering

        let field = open.window.searchField
        await SearchPanelWindowTests.focus(open, field)
        let panelVisible = !field.driver.panel.isHidden
        await SearchPanelWindowTests.type("message", open, field)
        let suggestions = field.driver.panel.content
        let suggestionHeaders = suggestions.sections.compactMap(\.header)

        let page = try await Self.search("message", in: open)
        let events = page.cards.map(\.result.record.event)
        let marked = page.cards.allSatisfy { !$0.result.matches.isEmpty }
        let sorts = page.model.sorts
        let filters = await open.window.seamResultsSource(of: open.session).filters()
        let chips = page.chips.map(\.role)
        await open.close()

        #expect(turned == .searchFile)
        #expect(panelVisible)
        #expect(suggestions.chips.isEmpty)
        #expect(suggestionHeaders.allSatisfy { [.conversations, .people, .recentSearches].contains($0) })
        #expect(chips == [.from, .in, .toggle(.mentionsMe), .toggle(.hasLink), .toggle(.inThread), .toggle(.lastSevenDays), .more])
        #expect(events.count == 30)
        #expect(Set(events).count == 30)
        #expect(events.allSatisfy { $0.rawValue.hasPrefix("$m") })
        #expect(marked)
        #expect(sorts == [.relevance, .newest, .oldest])
        #expect(filters == SearchHonouredFilters(toggles: [.mentionsMe, .hasLink, .inThread, .lastSevenDays], facets: [.people, .conversations]))
    }

    /// Uses the app's production engine wiring with the suite's isolated root and a quiet presenter.
    static func launchEngines(time: TimeSource) throws -> SearchFileConfiguration? {
        let library = try AppLaunchRefusalTests.Library.make()
        let bundle = try AppLaunchRefusalTests.bundle(suite: "gui", build: String(repeating: "a", count: 32))
        let environment = ["FABRIC_DATA_ROOT": library.own.path(percentEncoded: false), "FABRIC_KEYCHAIN_RUN": "search-window"]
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
        await open.scene.settle { search.page.cards.count == 30 && search.page.model.sorts.isEmpty == false }
        return search.page
    }
}

/// Fills the Mentions tab's ledger past the old name-only fixture, without indexing any of the synthetic IDs.
/// A full ledger with the given room and oldest timestamp.
/// Binds the room and the first timestamp.
/// Creates one highlight per timestamp, starting at the fixture's supplied floor.
private let searchWindowMentionLedger: some StoreStatement<Parameters<RoomNid, Int64>> = NotifyModule.statement(
    """
    WITH RECURSIVE entries(n) AS (SELECT 0 UNION ALL SELECT n + 1 FROM entries WHERE n < 4999)
    INSERT INTO notify_history (room_nid, event_id, thread_kind, kind, origin_ts)
    SELECT ?1, '$older-ledger-' || n || ':example.org', 1, 1, ?2 + n FROM entries
    """
)
