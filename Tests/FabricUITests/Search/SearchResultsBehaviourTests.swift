import AppKit
import FabricCore
import FabricPresentation
import FabricSearch
import FabricStore
import FabricTestScratchTesting
import FabricUI
import Foundation
import Observation
import Testing

/// The results card's behaviour over a real account store (DESIGN.md 3.6.3 to 3.6.6): choosing results across queries
/// and after the results replaced a chosen one, the counts and note of the newest query only, connectivity followed
/// while results show, and the scope control naming the conversation it searches.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SearchResultsBehaviourTests {
    /// The room of the tests.
    nonisolated static let room = try! RoomId("!find:example.org")

    /// A store holding "alpha one" and "beta two" in the room, the results card over it with every opened destination
    /// recorded, and its window.
    static func results(
        describer: (any SearchResultsDescribing)? = nil, search wrap: (SearchSession) -> any SearchQuerying = { $0 }
    ) async throws -> Rig {
        let store = try await ListsStore.make()
        try await store.join(room, name: "Find", members: [ListsStore.alice])
        _ = try await store.sync([
            ListsMessage("$alpha", in: room, body: "alpha one", at: 1_700_000_100_000), ListsMessage("$beta", in: room, body: "beta two", at: 1_700_000_200_000),
        ])
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let opened = OpenedDestinations()
        let results = SearchResultsViewController(account: ListsStore.account, scheduler: scheduler, describer: describer) { opened.list.append($0) }
        let window = SideListsTests.window(for: results, size: NSSize(width: 532, height: 700))
        let model = SearchModel(session: wrap(SearchSession(readers: store.readers, damage: ListsIgnoredDamage())), server: .localOnly)
        results.show(model)
        return Rig(store: store, frames: frames, scheduler: scheduler, results: results, window: window, opened: opened)
    }

    /// A new query clears the list's selection: the result at the row chosen last time opens when chosen. Once the
    /// results replaced the chosen result again (Back below 980 pt), choosing it again opens it again.
    @Test func resultsOpenAfterANewQueryAndAfterTheResultsReturn() async throws {
        // Arrange
        let rig = try await Self.results()
        let results = rig.results
        results.search("alpha", scope: .everywhere)
        await rig.frames.run { results.displayed.count == 1 && rig.scheduler.state == .paused }
        results.choose(try EventId("$alpha"))
        let alphaRow = results.table.selectedRow

        // Act
        results.search("beta", scope: .everywhere)
        await rig.frames.run { results.displayed.map(\.hit.event) == [try! EventId("$beta")] && rig.scheduler.state == .paused }
        let betaRow = results.items.firstIndex { if case .message = $0 { true } else { false } }
        results.choose(try EventId("$beta"))
        results.choose(try EventId("$beta"))
        let beforeReturn = rig.opened.list
        results.resultsReturned()
        results.choose(try EventId("$beta"))
        let afterReturn = rig.opened.list
        rig.window.close()
        await rig.store.release()

        // Assert
        let alpha = Destination.event(ListsStore.account, Self.room, try EventId("$alpha"), .main)
        let beta = Destination.event(ListsStore.account, Self.room, try EventId("$beta"), .main)
        #expect(alphaRow == betaRow)
        #expect(beforeReturn == [alpha, beta])
        #expect(afterReturn == [alpha, beta, beta])
    }

    /// The Files count and the encrypted-scope sentence come from the newest query's listing: once the local index
    /// fails for the next query ("Search isn't available right now."), neither the previous query's files nor its note
    /// stay on screen.
    @Test func countsAndNoteNeverComeFromThePreviousQuery() async throws {
        // Arrange
        let rig = try await Self.results(describer: FileDescriber()) { FailingSearch(inner: $0, failing: "broken") }
        let results = rig.results
        results.search("alpha", scope: .everywhere)
        await rig.frames.run { results.content?.counts[.files] == 1 && rig.scheduler.state == .paused }
        let listed = (results.content?.counts[.files], results.content?.coverageNote?.encryptedHere)

        // Act
        results.search("broken", scope: .everywhere)
        await rig.frames.run { results.items.contains(.unavailable) && rig.scheduler.state == .paused }
        let failed = (results.content?.counts[.files], results.content?.coverageNote)
        rig.window.close()
        await rig.store.release()

        // Assert
        #expect(listed.0 == 1)
        #expect(listed.1 == true)
        #expect(failed.0 == 0)
        #expect(failed.1 == nil)
    }

    /// Going offline while results show asks for a frame at once: the server row is disabled and the coverage note
    /// says server results come back online, with no new query or page; coming back online enables the row again.
    @Test func goingOfflineAndBackShowsWhileResultsShow() async throws {
        // Arrange
        let store = try await ListsStore.make()
        try await store.join(Self.room, name: "Find", members: [ListsStore.alice])
        _ = try await store.syncLimited([ListsMessage("$new", in: Self.room, body: "budget review", at: 1_700_000_200_000)], prevBatch: "earlier")
        let frames = HandFrameSource()
        let scheduler = FrameScheduler(source: frames)
        let results = SearchResultsViewController(account: ListsStore.account, scheduler: scheduler, open: { _ in })
        let window = SideListsTests.window(for: results, size: NSSize(width: 532, height: 700))
        let source = StoringServerSearch(store: store, message: ListsMessage("$old", in: Self.room, body: "budget plan", at: 1_700_000_100_000))
        let model = SearchModel(
            session: SearchSession(readers: store.readers, damage: ListsIgnoredDamage()),
            server: .available(FixedRoomsStarter(source: source, rooms: [Self.room], readers: store.readers)))
        let connectivity = Connectivity()
        results.server = .full(server: "example.org")
        results.online = { connectivity.online }
        results.show(model)
        results.search("budget", scope: .everywhere)
        await frames.run { results.content?.server.row == .offered(enabled: true) && scheduler.state == .paused }

        // Act
        connectivity.online = false
        let askedOffline = scheduler.state != .paused
        await frames.run { scheduler.state == .paused }
        let offline = (results.content?.server.row, results.content?.coverageNote?.offline)
        connectivity.online = true
        let askedOnline = scheduler.state != .paused
        await frames.run { scheduler.state == .paused }
        let online = results.content?.server.row
        window.close()
        await store.release()

        // Assert
        #expect(askedOffline)
        #expect(offline.0 == .offered(enabled: false))
        #expect(offline.1 == true)
        #expect(askedOnline)
        #expect(online == .offered(enabled: true))
    }

    /// The scope control names the conversation it searches, the one it offers, whichever conversation shows beside
    /// the results.
    @Test func scopeControlNamesTheConversationItSearches() async throws {
        // Arrange
        let rig = try await Self.results()
        let results = rig.results
        var named: [(SearchScopeChoice, String?)] = []
        results.scopeChanged = { named.append(($0, $1?.text)) }
        results.offerScope((Self.room, SearchScopeName(name: "design-review", glyph: .number)))
        results.search("alpha", scope: .everywhere)

        // Act
        results.header.scope.selectedSegment = 1
        results.header.scope.sendAction(results.header.scope.action, to: results.header.scope.target)
        results.header.scope.selectedSegment = 0
        results.header.scope.sendAction(results.header.scope.action, to: results.header.scope.target)
        await rig.frames.run { results.displayed.count == 1 && rig.scheduler.state == .paused }
        rig.window.close()
        await rig.store.release()

        // Assert
        #expect(named.map(\.0) == [.conversation(Self.room), .everywhere])
        #expect(named.map(\.1) == ["#design-review", nil])
        #expect(results.scope == .everywhere)
    }
}

/// The parts of a results card test.
@MainActor
struct Rig {
    /// The store.
    let store: ListsStore
    /// The frames.
    let frames: HandFrameSource
    /// The scheduler.
    let scheduler: FrameScheduler
    /// The results card.
    let results: SearchResultsViewController
    /// Its window.
    let window: NSWindow
    /// What it opened.
    let opened: OpenedDestinations
}

/// The destinations a results card opened, in order.
@MainActor
final class OpenedDestinations {
    /// The destinations.
    var list: [Destination] = []
}

/// Whether the account is online, observable as the room list's freshness is.
@MainActor
@Observable
final class Connectivity {
    /// Online.
    var online = true
}

/// A search that fails one text with a damaged index, and answers every other as the store does.
struct FailingSearch: SearchQuerying {
    /// The store's search.
    let inner: SearchSession
    /// The text that fails.
    let failing: String

    /// The first page, or the failure.
    func firstPage(_ query: SearchQuery) async throws(SearchFailure) -> SearchOutcome {
        guard query.text.revealForDisplay() != failing else {
            throw .indexDamaged
        }
        return try await inner.firstPage(query)
    }

    /// The next page.
    func nextPage(_ query: SearchQuery, after cursor: SearchCursor) async throws(SearchFailure) -> SearchOutcome {
        try await inner.nextPage(query, after: cursor)
    }
}

/// A describer listing each hit as a card and one file, in a scope holding an encrypted conversation.
struct FileDescriber: SearchResultsDescribing {
    /// Cards of the hits, one document and the encrypted-scope fact.
    func listing(of hits: [SearchHit], sources: [EventId: SearchResultSource], query: String, scope: SearchScopeChoice, now: Date) async -> SearchListing {
        let sender = SearchSender(user: nil, name: "Alice")
        let cards = hits.map { SearchMessageCard(hit: $0, context: .room(name: "Find", mark: .publicRoom), sender: sender, time: "", onServer: false, marks: []) }
        let file = SearchFileResult(
            event: try! EventId("$file"), room: SearchResultsBehaviourTests.room, name: "\(query).pdf", kind: .document, sender: sender, roomName: "Find", date: "")
        return SearchListing(cards: cards, files: [file], encryptedInScope: true)
    }

    /// No conversations.
    func conversations(matching text: String) async -> [SearchConversation] {
        []
    }

    /// No conversations.
    func conversations(of rooms: [RoomId]) async -> [SearchConversation] {
        []
    }
}
