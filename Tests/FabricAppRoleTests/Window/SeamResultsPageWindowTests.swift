import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricPlatform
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
    /// With the suite variable set to the earlier engine, the rows are the newest 30 of the 80 messages the store holds that
    /// say "message", newest first, every one of them a message of the two rooms; Newest is the only order offered,
    /// since today's engine neither ranks nor reads back, and no toggle or popover, since it searches the typed words
    /// alone.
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
        #expect(filters == SearchHonouredFilters(toggles: [], facets: []))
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
    /// and Most Relevant, Newest and Oldest offered, every toggle and popover but "Mentions me", which the file does
    /// not index. The move rests a second before each step on this Mac's clock, which only the test moves, so the
    /// test moves it a second at a time until the gate turns.
    /// Mistake: the window still asking today's engine with the switch on, the file's spans dropped, or the sorts of
    /// today's engine offered over the file.
    @Test func theDefaultAppSearchesTheFileOnceTheMoveEnds() async throws {
        // Arrange
        let time = ManualTimeSource()
        let engines = try Self.launchEngines(time: time.timeSource)
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: time, search: engines) { scene, _ in
            scene.parts.searchResultsPage = true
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
        let content = try #require(open.window.window?.contentView)
        await open.scene.settled {
            open.window.perform(.search)
            SearchWindowTests.type("message", into: field)
        }
        let panel: NSView = field.panelGeneration == .current ? field.suggestions : field.driver.panel
        let panelVisible = panel.isDescendant(of: content) && !panel.isHidden
        let suggestionsOfferMentions = WindowShellTests.views(in: panel).contains { view in
            view.accessibilityLabel()?.caseInsensitiveCompare("Mentions me") == .orderedSame
        }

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
        #expect(!suggestionsOfferMentions)
        #expect(chips.contains(.toggle(.hasLink)))
        #expect(!chips.contains(.toggle(.mentionsMe)))
        #expect(events.count == 30)
        #expect(Set(events).count == 30)
        #expect(events.allSatisfy { $0.rawValue.hasPrefix("$m") })
        #expect(marked)
        #expect(sorts == [.relevance, .newest, .oldest])
        #expect(filters == SearchHonouredFilters(toggles: [.hasLink, .inThread, .lastSevenDays], facets: [.people, .conversations]))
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
