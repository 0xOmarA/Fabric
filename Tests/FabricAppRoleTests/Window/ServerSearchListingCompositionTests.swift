import AppKit
import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricJSON
import FabricPresentation
import FabricRuntime
import FabricSearch
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricUI
import Testing

/// Older results through the account's search service and its real lease.
/// Each test scripts `POST /search` on the wire and reads what the service lists.
///
/// No wait has a clock or a time limit: a test waits for the account's ownership (`waitUntilOwned`), opens the pane inside
/// the scene (`searchModel(of:for:)`), so its model's query and server-search tasks are tracked work of the scene, and then
/// settles the scene until the pane model shows what it waits for (`untilResults`), so every count it reads is final,
/// and a model that never shows it fails the wait once the scene comes to rest.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct ServerSearchListingCompositionTests {
    /// The path of the server search.
    static let searchPath = "/_matrix/client/v3/search"
    /// The scene's first room.
    static let room = try! RoomId("!room0:fabric.test")

    /// A partial zero-result page offers older history, and only the button searches the eligible rooms.
    @Test func partialResultsSearchOlderHistoryOnlyOnRequest() async throws {
        // Arrange
        let encrypted = try RoomId("!room1:fabric.test")
        let old = try EventId("$old-fossil:fabric.test")
        let remote = #"{"event_id":"$old-fossil:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"the fossilrecord notes"}}"#
        let open = try await OpenWindow.launch(rooms: 2, state: [1: [Self.encryption]]) { scene, account in
            try await scene.sync(
                [
                    SceneMessage.text("$recent-fossil:fabric.test", in: Self.room, body: "a recent note", at: 1_700_000_200_000),
                    SceneMessage.text("$recent-private:fabric.test", in: encrypted, body: "a private note", at: 1_700_000_200_000),
                ], in: account.key, history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.answer(results: [remote], highlights: ["fossilrecord"]))
        }
        await open.waitUntilOwned()
        let search = try #require(open.window.search)
        let page = search.page
        page.model.choose(.messages)

        // Act
        search.search(for: "fossilrecord")
        await open.scene.settle {
            if case .shown(let shown) = page.model.state { shown.request.text == "fossilrecord" } else { false }
        }
        page.refresh()
        let empty = (page.emptyTitle.stringValue, page.emptyHint.stringValue, page.cards.isEmpty)
        let offer = page.document.subviews.compactMap { $0 as? NSButton }.first {
            !$0.isHidden && $0.title == "Search Older Messages on the Server"
        }
        let enabled = offer?.isEnabled == true
        let localRequests = open.scene.transport.count(.post, Self.searchPath)
        offer?.performClick(nil)
        await open.scene.settle { page.model.server != .searching }
        page.refresh()
        let results = page.cards.map(\.result)
        let requests = open.scene.transport.requests(.post, Self.searchPath)
        await open.close()

        // Assert
        #expect(empty.0 == "No matches in the history searched")
        #expect(empty.1.contains("Some history hasn't been searched.") && empty.2)
        #expect(enabled)
        #expect(localRequests == 0)
        #expect(results.map(\.record.event) == [old])
        #expect(results.map(\.found) == [.serverOnly])
        #expect(requests.count == 1)
        let body = try JSONDocument.parse(try #require(requests.first).body).root
        let rooms = try body["search_categories"]?["room_events"]?["filter"]?["rooms"]?.elements().map { try $0.string() }
        #expect(rooms == [Self.room.rawValue])
    }

    /// Searching "plans" finds nothing locally; the server's one result, "planning session" with the highlight
    /// "planning", is listed after the server page, labelled as the server's, with the server's word to emphasise,
    /// and stored by the runtime as an island, so opening it needs no `/context` or `/event` request.
    @Test func serverResultTheLocalIndexCannotMatchIsListed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: Self.room, body: "recent note", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.answer(results: [Self.planning], highlights: ["planning"]))
        }
        await open.waitUntilOwned()
        let model = try await Self.searchModel(of: open, for: "plans")
        await Self.untilResults(of: model, in: open) { $0.server == .offered }
        let localOnly = Self.events(of: model)

        // Act
        model.searchServer()
        await Self.untilResults(of: model, in: open) { $0.server == .finished || Self.stopped($0.server) }
        let results = try #require(Self.results(of: model))
        let stored = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) in
            try snapshot.query(EventArrivalQuery.ofEvent, "$planning:fabric.test")
        }
        let fetches = open.scene.transport.paths.filter { $0.contains("/context/") || $0.contains("/event/") }
        await open.close()

        // Assert
        #expect(localOnly.isEmpty)
        #expect(results.hits.map(\.event) == [try EventId("$planning:fabric.test")])
        #expect(results.hits.map(results.source(of:)) == [.server])
        #expect(results.hits.map(\.emphasis) == [.serverHighlights([UserText("planning")])])
        #expect(results.hits.map(\.text) == [UserText("planning session")])
        #expect(stored == [Arrival.serverSearch.rawValue])
        #expect(fetches.isEmpty)
    }

    /// The server searches room names and topics: a returned `m.room.name` and `m.room.topic` change are listed with
    /// their text (the topic's `text/plain` rendering of `m.topic`) and say what they are.
    @Test func roomNameAndTopicServerResultsAreListed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: Self.room, body: "recent note", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.answer(results: [Self.nameChange, Self.topicChange], highlights: ["budget"]))
        }
        await open.waitUntilOwned()
        let model = try await Self.searchModel(of: open, for: "budget")
        await Self.untilResults(of: model, in: open) { $0.server == .offered }

        // Act
        model.searchServer()
        await Self.untilResults(of: model, in: open) { $0.server == .finished || Self.stopped($0.server) }
        let results = try #require(Self.results(of: model))
        let fetches = open.scene.transport.paths.filter { $0.contains("/context/") || $0.contains("/event/") }
        await open.close()

        // Assert
        #expect(results.hits.map(\.event) == [try EventId("$name:fabric.test"), try EventId("$topic:fabric.test")])
        #expect(results.hits.map(\.kind) == [.roomNameChange, .roomTopicChange])
        #expect(results.hits.map(\.text) == [UserText("Budget planning"), UserText("budget topic")])
        #expect(fetches.isEmpty)
    }

    /// An account whose only room with older history is encrypted is never offered the server search, and asking
    /// anyway sends no `POST /search`.
    @Test func encryptedRoomWithGapsNeverOffersServerSearch() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, state: [0: [Self.encryption]]) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: Self.room, body: "budget note", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.answer(results: [], highlights: []))
        }
        await open.waitUntilOwned()
        let model = try await Self.searchModel(of: open, for: "budget")
        await Self.untilResults(of: model, in: open) { _ in true }

        // Act
        model.searchServer()
        let results = try #require(Self.results(of: model))
        let searches = open.scene.transport.count(.post, Self.searchPath)
        await open.close()

        // Assert
        #expect(results.hits.map(\.event) == [try EventId("$new:fabric.test")])
        #expect(results.server == .notOffered)
        #expect(searches == 0)
    }

    /// Of an encrypted room, a room of unknown encryption and an unencrypted room, all with older history, the offer
    /// shows, and the one request's filter names exactly the unencrypted room, so the typed term never goes out with
    /// the others.
    @Test func mixedRoomsSendOnlyTheUnencryptedRoomInTheFilter() async throws {
        // Arrange
        let rooms = try (0..<3).map { try RoomId("!room\($0):fabric.test") }
        let open = try await OpenWindow.launch(rooms: 3, state: [0: [Self.encryption]]) { scene, account in
            try await scene.sync(
                rooms.enumerated().map { SceneMessage.text("$new\($0.offset):fabric.test", in: $0.element, body: "budget \($0.offset)", at: 1_700_000_200_000) },
                in: account.key, history: .gapAbove("t-older"))
            try await scene.writeAsOwner(of: account.key, projections: false) { txn throws(StoreFailure) in
                guard case .interned(let nid) = try txn.lookup(rooms[1]) else {
                    return
                }
                try txn.execute(EncryptionRowRemoval.ofRoom, nid, effect: .changes([.roomState: [.room(rooms[1])]]))
            }
            scene.transport.answer(.post, Self.searchPath, status: 200, body: Self.answer(results: [], highlights: []))
        }
        await open.waitUntilOwned()
        let model = try await Self.searchModel(of: open, for: "budget")
        await Self.untilResults(of: model, in: open) { _ in true }
        let offer = Self.results(of: model)?.server

        // Act
        model.searchServer()
        await Self.untilResults(of: model, in: open) { $0.server == .finished || Self.stopped($0.server) }
        let requests = open.scene.transport.requests(.post, Self.searchPath)
        await open.close()

        // Assert
        #expect(offer == .offered)
        #expect(requests.count == 1)
        let body = try JSONDocument.parse(try #require(requests.first).body).root
        let filter = try body["search_categories"]?["room_events"]?["filter"]?["rooms"]?.elements().map { try $0.string() }
        #expect(filter == [rooms[2].rawValue])
    }

    /// An unsupported server remains unsupported across queries and models for the account.
    @Test(arguments: [
        UnsupportedAnswer(status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#), UnsupportedAnswer(status: 405, body: ""),
    ])
    func serverThatDoesNotSearchStaysUnsupported(_ answer: UnsupportedAnswer) async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, account in
            try await scene.sync(
                [SceneMessage.text("$new:fabric.test", in: Self.room, body: "budget note", at: 1_700_000_200_000)], in: account.key,
                history: .gapAbove("t-older"))
            scene.transport.answer(.post, Self.searchPath, status: answer.status, body: answer.body)
        }
        await open.waitUntilOwned()
        let model = try await Self.searchModel(of: open, for: "budget")
        await Self.untilResults(of: model, in: open) { $0.server == .offered }

        // Act
        model.searchServer()
        await Self.untilResults(of: model, in: open) { $0.server != .searching }
        let progress = Self.results(of: model)?.server
        await open.scene.settled { model.query("note", scope: .account) }
        await Self.untilResults(of: model, in: open) { $0.query.text.revealForDisplay() == "note" }
        let next = Self.results(of: model)?.server
        await open.scene.settled { open.window.show(session: open.session) }
        let again = try await Self.searchModel(of: open, for: "budget")
        await Self.untilResults(of: again, in: open) { _ in true }
        let afterSwitch = Self.results(of: again)?.server
        let requests = open.scene.transport.count(.post, Self.searchPath)
        await open.close()

        // Assert
        #expect(progress == .unsupported)
        #expect(next == .unsupported)
        #expect(again !== model)
        #expect(afterSwitch == .unsupported)
        #expect(requests == 1)
    }

    /// Starts the account's search service within the scene so its tasks are counted there.
    static func searchModel(of open: OpenWindow, for text: String) async throws -> SearchModel {
        var model: SearchModel?
        await open.scene.settled {
            let session = open.session
            let surface = session.surface
            let server: SearchServerSide =
                if case .offered = session.capabilities.availability(of: .serverSearch) {
                    .available(ServerSearchSession(readers: surface.readers, source: surface.serverSearch, plaintext: DecryptedPayloadSearchSource()))
                } else {
                    .localOnly
                }
            let next = SearchModel(
                session: surface.messageSearch.view(), server: server, support: session.serverSearchSupport,
                census: ResourceCensus(activity: open.scene.parts.time.activity))
            next.query(text, scope: .account)
            model = next
        }
        return try #require(model)
    }

    /// Returns once `model` shows results that satisfy `done`, settling `open`'s scene (`AppScene.settle(until:)`, woken by
    /// the model's observed changes as by the scene's own events); the wait fails once the scene comes to rest without
    /// them.
    static func untilResults(
        of model: SearchModel, in open: OpenWindow, sourceLocation: SourceLocation = #_sourceLocation, _ done: (SearchResults) -> Bool
    ) async {
        await open.scene.settle(until: { results(of: model).map(done) ?? false }, sourceLocation: sourceLocation)
    }

    /// The shown results, nil while none are shown.
    static func results(of model: SearchModel) -> SearchResults? {
        if case .results(let results) = model.state { results } else { nil }
    }

    /// The events listed.
    static func events(of model: SearchModel) -> [EventId] {
        results(of: model)?.hits.map(\.event) ?? []
    }

    /// Whether the server search stopped without listing: never offered, or its page failed.
    static func stopped(_ progress: ServerSearchProgress) -> Bool {
        switch progress {
        case .notOffered, .failed, .unsupported: true
        case .offered, .searching, .more, .finished: false
        }
    }

    /// The room's `m.room.encryption`, set at join.
    static let encryption = SceneState(type: "m.room.encryption", content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)

    /// The stemmed result.
    static let planning =
        #"{"event_id":"$planning:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"planning session"}}"#
    /// A room name change.
    static let nameChange =
        #"{"event_id":"$name:fabric.test","room_id":"!room0:fabric.test","type":"m.room.name","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000100000,"content":{"name":"Budget planning"}}"#
    /// A topic change with an HTML and a plain rendering in `m.topic`.
    static let topicChange =
        #"{"event_id":"$topic:fabric.test","room_id":"!room0:fabric.test","type":"m.room.topic","state_key":"","sender":"@alice:fabric.test","origin_server_ts":1700000090000,"content":{"topic":"old budget topic","m.topic":{"m.text":[{"mimetype":"text/html","body":"<b>budget topic</b>"},{"body":"budget topic"}]}}}"#

    /// A last page of `results` (event JSON, newest first), each with empty context, and `highlights`.
    static func answer(results: [String], highlights: [String]) -> String {
        let items = results.map { #"{"rank":1.0,"result":\#($0),"context":{"start":"t-before","end":"t-after","events_before":[],"events_after":[]}}"# }
        let words = highlights.map { "\"\($0)\"" }.joined(separator: ",")
        return #"{"search_categories":{"room_events":{"count":\#(results.count),"highlights":[\#(words)],"results":[\#(items.joined(separator: ","))]}}}"#
    }
}

/// The first arrival of a stored event.
enum EventArrivalQuery: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// `event.first_arrival`.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT e.first_arrival FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// Removes a room's encryption row, leaving its encryption unknown.
enum EncryptionRowRemoval: StoreStatement {
    /// By room.
    case ofRoom

    /// The room.
    typealias Bindings = RoomNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM room_encryption WHERE room_nid = ?" }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// A homeserver's answer to `POST /search` that says it does not search.
struct UnsupportedAnswer: Sendable, CustomTestStringConvertible {
    /// The status.
    let status: Int
    /// The body, empty for none.
    let body: String

    /// The status, as the test's case name.
    var testDescription: String {
        "\(status)"
    }
}
