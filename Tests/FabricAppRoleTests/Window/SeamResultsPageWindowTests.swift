import AppKit
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricSearch
import FabricPlatform
import FabricSearchWiring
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
    /// Today's engine (the shipped choice): the rows are the newest 30 of the 80 messages the window's store holds that
    /// say "message", newest first, every one of them a message of the two rooms; Newest is the only order offered,
    /// since today's engine neither ranks nor reads back, and no toggle or popover, since it searches the typed words
    /// alone.
    /// Mistake: the page left on today's results card, a page of another source, or an order offered that the engine
    /// cannot honour.
    @Test func todaysEngineListsTheStoresMessagesThroughTheSeam() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 40, time: ManualTimeSource()) { scene, _ in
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

    /// Today's engine cannot take `has:file` and knows no message kinds, so the Files kind lists the hits whose stored
    /// message is a file, under the file's own name, and no text message that says the same word.
    /// Mistake: Files empty on today's engine (a kind offered that lists nothing), or a text message listed as a file.
    @Test func todaysEngineListsFilesByTheirStoredMessage() async throws {
        // Arrange
        let room = try RoomId("!room0:fabric.test")
        let notes = SceneMessage(
            room: room, id: "$notes:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.file","body":"photo-notes.pdf","url":"mxc://fabric.test/notes","info":{"mimetype":"application/pdf","size":1234}}"#,
            timestamp: 1_700_000_090_000)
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

    /// The search file (the switch on, with the wiring linked): once the move has written the account into the file the
    /// gate turns, and the same typed query is answered by the file, with the words marked as the file graded them,
    /// and Most Relevant, Newest and Oldest offered, every toggle and popover but "Mentions me", which the file does
    /// not index. The move rests a second before each step on this Mac's clock, which only the test moves, so the
    /// test moves it a second at a time until the gate turns.
    /// Mistake: the window still asking today's engine with the switch on, the file's spans dropped, or the sorts of
    /// today's engine offered over the file.
    @Test func theSearchFileListsTheSameMessagesOnceTheMoveEnds() async throws {
        // Arrange
        let engines = MessageSearchEngines(choice: .searchFile, searchFile: SearchFileEngines(now: { 1_700_000_200_000 }))
        let time = ManualTimeSource()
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
        let page = try await Self.search("message", in: open)
        let events = page.cards.map(\.result.record.event)
        let marked = page.cards.allSatisfy { !$0.result.matches.isEmpty }
        let sorts = page.model.sorts
        let filters = await open.window.seamResultsSource(of: open.session).filters()
        await open.close()

        // Assert
        #expect(turned == .searchFile)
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
