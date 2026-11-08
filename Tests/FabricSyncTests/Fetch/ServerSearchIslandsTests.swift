import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// The island merge of a server search page (DC 7.5, 14.9) over a scripted room. `AccountServerSearchIntegrationTests`
/// runs the runtime's adapter over it against tuwunel.
@Suite(.serialized, .scratchDirectory)
struct ServerSearchIslandsTests {
    /// One page of four results: two older results whose contexts overlap, a result already stored in main, and a
    /// result of a room the request did not name. The overlapping pair becomes one island holding their contexts once,
    /// in server order, stored with `Arrival.serverSearch`; the stored result and main are unchanged; the other room's
    /// result is neither stored nor reported.
    @Test func overlappingContextsFoldIntoOneIslandAndOtherRoomIsLeftOut() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "ss", head: 41))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let mainBefore = try await fixture.shape().shape.main
        let foreign: JSONValue = [
            "event_id": "$foreign", "room_id": "!other:server.example", "sender": "@peer:server.example", "type": "m.room.message",
            "origin_server_ts": 1_700_000_000_100, "content": ["msgtype": "m.text", "body": "message foreign"],
        ]
        let results = try Self.results([
            try Self.result(12, before: 9...11, after: 13...15, fixture: fixture),
            try Self.result(14, before: 11...13, after: 15...17, fixture: fixture),
            try Self.result(38, before: 35...37, after: 39...40, fixture: fixture),
            ["result": foreign, "context": ["events_before": [], "events_after": []]],
        ])
        let islands = ServerSearchIslands(
            writer: fixture.writer, settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads()), time: fixture.time)

        // Act
        let stored = try await islands.store(results, receivedAt: fixture.time.continuousNow, rooms: [fixture.room.room], trace: .random())
        let shape = try await fixture.shape().shape
        let arrival = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ArrivalQuery.ofEvent, "$sse12") }
        let foreignStored = try await fixture.read { snapshot throws(StoreFailure) in try snapshot.query(ArrivalQuery.ofEvent, "$foreign") }

        // Assert
        #expect(stored.map(\.event) == [try fixture.room.eventID(12), try fixture.room.eventID(14), try fixture.room.eventID(38)])
        #expect(stored.map(\.originServerTimestamp) == [1_700_000_000_012, 1_700_000_000_014, 1_700_000_000_038])
        #expect(shape.islands.count == 1)
        #expect(shape.islands.first?.compactMap(\.event) == Array(9...17))
        #expect(shape.main == mainBefore)
        #expect(arrival == [Arrival.serverSearch.rawValue])
        #expect(foreignStored.isEmpty)
    }

    /// One search result with its context, in the wire order of `POST /search` (`events_before` newest first).
    private static func result(_ index: Int, before: ClosedRange<Int>, after: ClosedRange<Int>, fixture: PaginationFixture) throws -> JSONValue {
        let server = fixture.server
        let room = fixture.room
        return [
            "result": server.eventJSON(index, of: room),
            "context": .object(
                JSONObject(members: [
                    .init(key: "start", value: .string(try ServerRoom.token(before.lowerBound).rawValue)),
                    .init(key: "end", value: .string(try ServerRoom.token(after.upperBound + 1).rawValue)),
                    .init(key: "events_before", value: .array(before.reversed().map { server.eventJSON($0, of: room) })),
                    .init(key: "events_after", value: .array(after.map { server.eventJSON($0, of: room) })),
                ])),
        ]
    }

    /// The results of a decoded `POST /search` response holding `items`.
    private static func results(_ items: [JSONValue]) throws -> [SearchResponseSearchCategoriesRoomEventsResults] {
        let body: JSONValue = ["search_categories": ["room_events": ["count": .number(JSONNumber(Int64(items.count))), "results": .array(items)]]]
        let response = try Search.decode(HTTPResponse(status: 200, body: .memory(body.encoded())))
        return response.searchCategories.roomEvents?.results ?? []
    }
}

/// Reads an event's first arrival code.
private enum ArrivalQuery: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID text.
    typealias Bindings = String
    /// The `first_arrival` code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        "SELECT e.first_arrival FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?1"
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}
