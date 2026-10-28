import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Foundation
import Testing

/// Jump to date through the pagination controller (DC 9.9 "Jump to date"; `room_event_by_timestamp.yaml`): the
/// controller asks `/timestamp_to_event` with the instant and direction, focuses the event it names through `/context`,
/// and centres the nearest message from it in that direction, paging toward it within the demand's budget when the
/// placed rows hold none. `M_NOT_FOUND` is the typed "no event in that direction", and a message more than a day away is
/// marked outside the range. The scripted server is the weaker oracle; `FocusIntegrationTests` jumps against tuwunel.
///
/// Every room's main holds its ten newest messages (`e21` to `e30`); event `i` was sent at `1_700_000_000_000 + i` ms
/// and event 0 is the room's `m.room.create`.
@Suite(.scratchDirectory)
struct FocusDateTests {
    /// The request carries the instant and `dir=f`, one `/context` follows for the event the server named, and the
    /// answer centres that message in the island the context placed, within the range.
    @Test func focusDateAsksTimestampThenContextAndPlacesTheIsland() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "da")
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(5)))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.sent(4), .forward))
        let asked = await room.fixture.server.requests(.timestamp)
        let contexts = await room.fixture.server.requests(.context)

        // Assert
        #expect(DateRoom.landing(result) == DateLanding(event: try room.id(5), role: .island, timestamp: DateRoom.sent(5), range: .withinRange))
        #expect(asked.map { DateRoom.query(of: $0) } == [["dir": "f", "ts": "1700000000004"]])
        #expect(contexts.map(DateRoom.pathEvent) == [try room.id(5).rawValue])
    }

    /// A 404 `M_NOT_FOUND` means no event lies after the instant: the answer is the typed `noEventInDirection`, not a
    /// failure, and no `/context` is asked.
    @Test func focusDateNotFoundIsTypedNotAFailure() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "dn")
        await room.fixture.server.script(.timestamp, .failure(.rejected(.notFound, status: 404)))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.sent(40), .forward))
        let contexts = await room.fixture.server.requests(.context).count

        // Assert
        #expect(result == .focusedDate(.noEventInDirection))
        #expect(contexts == 0)
    }

    /// The server names the room's `m.room.create`, a state event the jump never centres: the answer centres the next
    /// message, `e1`, from the same island.
    @Test func focusDateOnAHiddenStateEventCentresTheNextShownMessage() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "dh")
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(0)))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.sent(0), .forward))
        let contexts = await room.fixture.server.requests(.context)

        // Assert
        #expect(DateRoom.landing(result) == DateLanding(event: try room.id(1), role: .island, timestamp: DateRoom.sent(1), range: .withinRange))
        #expect(contexts.map(DateRoom.pathEvent) == [try room.id(0).rawValue])
    }

    /// The nearest message after an instant three days before it is still where the jump lands, marked outside the
    /// range with the instant it was sent, so the surface can say so.
    @Test func focusDateFarFromAnyMessageReportsOutsideRange() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "df")
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(5)))
        let threeDaysBefore = DateRoom.sent(5).advanced(by: .seconds(-3 * 86_400))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, threeDaysBefore, .forward))

        // Assert
        #expect(
            DateRoom.landing(result)
                == DateLanding(event: try room.id(5), role: .island, timestamp: DateRoom.sent(5), range: .outsideRange(closest: DateRoom.sent(5))))
    }

    /// A second jump the server answers with the same event finds it placed: it asks `/timestamp_to_event` again but no
    /// second `/context`.
    @Test func secondJumpToTheSameEventIsServedWithoutAnotherContextRequest() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "ds")
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(5)))
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(5)))
        _ = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.sent(4), .forward))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.sent(3), .forward))
        let asked = await room.fixture.server.requests(.timestamp).count
        let contexts = await room.fixture.server.requests(.context).count

        // Assert
        #expect(DateRoom.landing(result)?.event == (try room.id(5)))
        #expect(asked == 2)
        #expect(contexts == 1)
    }

    /// The server names a reaction whose context holds only reactions: the scan reaches the island's newer gap, the
    /// controller pages forward into it once, and the answer centres the message that page placed.
    @Test func focusDateWhoseIslandHoldsNoMessagePagesForwardToTheNextMessage() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "dp")
        let reaction = try EventId("$dp-reaction-1")
        let message = try EventId("$dp-later")
        await room.fixture.server.script(.timestamp, .body(["event_id": .string(reaction.rawValue), "origin_server_ts": 1_699_000_000_000]))
        await room.fixture.server.script(.context, .body(room.reactionsOnlyContext(around: reaction)))
        await room.fixture.server.script(
            .messages, .body(["start": "react-end", "chunk": [room.message(message, at: 1_699_000_050_000)], "end": "react-end-2"]))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, ServerInstant(milliseconds: 1_699_000_000_000), .forward))
        let pages = await room.fixture.server.requests(.messages)

        // Assert
        #expect(
            DateRoom.landing(result)
                == DateLanding(event: message, role: .island, timestamp: ServerInstant(milliseconds: 1_699_000_050_000), range: .withinRange))
        #expect(pages.map { DateRoom.query(of: $0)["dir"] } == ["f"])
        #expect(pages.map { DateRoom.query(of: $0)["from"] } == ["react-end"])
    }
}

/// A scripted room whose main holds its ten newest messages.
private struct DateRoom {
    /// The store, server and controller.
    let fixture: PaginationFixture

    /// The room.
    var room: RoomId {
        fixture.room.room
    }

    /// The room of `tag`.
    static func make(tag: String) async throws -> DateRoom {
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: tag, head: 31))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        return DateRoom(fixture: fixture)
    }

    /// When event `index` was sent.
    static func sent(_ index: Int) -> ServerInstant {
        ServerInstant(milliseconds: 1_700_000_000_000 + Int64(index))
    }

    /// The ID of event `index`.
    func id(_ index: Int) throws -> EventId {
        try fixture.room.eventID(index)
    }

    /// A `/timestamp_to_event` answer naming event `index`.
    func timestampAnswer(_ index: Int) -> JSONValue {
        ["event_id": .string("$\(fixture.room.tag)e\(index)"), "origin_server_ts": .number(JSONNumber(Self.sent(index).milliseconds))]
    }

    /// A `/context` answer around `focus`, a reaction, with one more reaction after it and no message.
    func reactionsOnlyContext(around focus: EventId) -> JSONValue {
        let target = "$\(fixture.room.tag)e25"
        let first = event(focus, type: "m.reaction", at: 1_699_000_000_000, content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target), "key": "👍"]])
        let second = event(
            try! EventId("$dp-reaction-2"), type: "m.reaction", at: 1_699_000_010_000,
            content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target), "key": "🎉"]])
        return ["event": first, "events_before": [], "events_after": [second], "start": "react-start", "end": "react-end"]
    }

    /// A text message.
    func message(_ id: EventId, at timestamp: Int64) -> JSONValue {
        event(id, type: "m.room.message", at: timestamp, content: ["msgtype": "m.text", "body": "later"])
    }

    /// An event of the room's peer.
    private func event(_ id: EventId, type: String, at timestamp: Int64, content: JSONValue) -> JSONValue {
        .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(id.rawValue)),
                JSONObject.Member(key: "room_id", value: .string(room.rawValue)),
                JSONObject.Member(key: "sender", value: "@peer:server.example"),
                JSONObject.Member(key: "type", value: .string(type)),
                JSONObject.Member(key: "origin_server_ts", value: .number(JSONNumber(timestamp))),
                JSONObject.Member(key: "content", value: content),
            ]))
    }

    /// Where a jump to date landed, `nil` unless it centred a message.
    static func landing(_ result: PaginationResult) -> DateLanding? {
        guard case .focusedDate(.centred(let focus)) = result else {
            return nil
        }
        return DateLanding(event: focus.placement.event, role: focus.placement.role, timestamp: focus.timestamp, range: focus.range)
    }

    /// The query items of a logged request, by name.
    static func query(of request: ScriptedRequest) -> [String: String] {
        let items = URLComponents(string: request.target)?.queryItems ?? []
        return Dictionary(items.compactMap { item in item.value.map { (item.name, $0) } }, uniquingKeysWith: { first, _ in first })
    }

    /// The event ID a logged `/context` request names in its path.
    static func pathEvent(_ request: ScriptedRequest) -> String {
        let path = request.target.split(separator: "?").first.map(String.init) ?? request.target
        return path.split(separator: "/").last.map { String($0).removingPercentEncoding ?? String($0) } ?? ""
    }
}

/// Where a jump landed, without the sequence's rowid.
private struct DateLanding: Sendable, Equatable {
    /// The message centred.
    let event: EventId
    /// Main or an island.
    let role: SequenceRole
    /// When it was sent.
    let timestamp: ServerInstant
    /// Whether it lies within a day of the instant asked.
    let range: DateFocusRange
}
