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

    /// Two results of senders known only from history (owner report R14): the server gave Hal's profile with his result
    /// (`profile_info`), so he is named at once; it gave none for Quinn (tuwunel never does), so the page says she is
    /// unnamed, and her member event as the server holds it now, once recorded, names her.
    @Test func aResultsSenderIsNamedByTheProfileGivenOrByTheirMemberEventNow() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "sp", head: 41))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let room = fixture.room.room
        let hal = try UserId("@hal:server.example")
        let quinn = try UserId("@quinn:server.example")
        let results = try Self.results([
            Self.historic("$hal1", from: hal, at: 3, in: room, profiles: [hal.rawValue: ["displayname": "Hal Jordan"]]),
            Self.historic("$quinn1", from: quinn, at: 5, in: room, profiles: [:]),
        ])
        let islands = ServerSearchIslands(
            writer: fixture.writer, settlement: FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads()), time: fixture.time)

        // Act
        let page = try await islands.storeNaming(results, receivedAt: fixture.time.continuousNow, rooms: [room], trace: .random())
        let before = try await Self.names([hal, quinn], in: room, fixture: fixture)
        try await islands.recordCurrent(
            [ServerSearchSenderAnswer(sender: ServerSearchSender(room: room, user: quinn), value: Self.memberEvent(of: quinn, named: "Quinn Mallory", in: room))],
            receivedAt: fixture.time.continuousNow, trace: .random())
        let after = try await Self.names([hal, quinn], in: room, fixture: fixture)

        // Assert
        #expect(page.results.map(\.sender) == [hal, quinn])
        #expect(page.unnamed == [ServerSearchSender(room: room, user: quinn)])
        #expect(before == ["Hal Jordan", nil])
        #expect(after == ["Hal Jordan", "Quinn Mallory"])
    }

    /// A result of `sender` sent `at` milliseconds after the room's first events, with no context events and the profiles
    /// `profiles` (`profile_info`).
    private static func historic(_ id: String, from sender: UserId, at offset: Int64, in room: RoomId, profiles: [String: JSONValue]) -> JSONValue {
        let event: JSONValue = .object(
            JSONObject(members: [
                .init(key: "event_id", value: .string(id)), .init(key: "room_id", value: .string(room.rawValue)),
                .init(key: "sender", value: .string(sender.rawValue)), .init(key: "type", value: "m.room.message"),
                .init(key: "origin_server_ts", value: .number(JSONNumber(1_700_000_000_000 + offset))),
                .init(key: "content", value: ["msgtype": "m.text", "body": "from history"]),
            ]))
        let info: JSONValue = .object(JSONObject(members: profiles.map { .init(key: JSONKey($0.key), value: $0.value) }))
        return ["result": event, "context": ["events_before": [], "events_after": [], "profile_info": info]]
    }

    /// `user`'s member event in `room` as `GET .../state/m.room.member/{user}?format=event` answers it.
    private static func memberEvent(of user: UserId, named name: String, in room: RoomId) -> JSONValue {
        .object(
            JSONObject(members: [
                .init(key: "event_id", value: .string("$member-\(user.rawValue)")), .init(key: "room_id", value: .string(room.rawValue)),
                .init(key: "sender", value: .string(user.rawValue)), .init(key: "type", value: "m.room.member"),
                .init(key: "state_key", value: .string(user.rawValue)), .init(key: "origin_server_ts", value: .number(JSONNumber(Int64(1_700_000_000_500)))),
                .init(key: "content", value: ["membership": "join", "displayname": .string(name)]),
            ]))
    }

    /// The names the shared reader gives `users` in `room`, nil for one it does not name.
    private static func names(_ users: [UserId], in room: RoomId, fixture: PaginationFixture) async throws -> [String?] {
        try await fixture.read { snapshot throws(StoreFailure) -> [String?] in
            var names: [String?] = []
            for user in users {
                switch try RoomSummaryRead.memberName(of: user, in: room, snapshot: snapshot) {
                case .named(let name): names.append(name.revealForDisplay())
                case .notNamed: names.append(nil)
                }
            }
            return names
        }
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
