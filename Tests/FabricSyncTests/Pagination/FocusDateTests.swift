import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Foundation
import Testing

/// Jump to date through the pagination controller (DC 9.9 "Jump to date"; `room_event_by_timestamp.yaml`): the
/// controller asks `/timestamp_to_event` with the instant and direction, focuses the event it names through `/context`,
/// and centres the nearest message from it in that direction, paging toward it within the demand's budget when the
/// placed rows hold none, and centring the server's event when the budget runs out first. `M_NOT_FOUND` is the typed "no
/// event in that direction", a message more than a day away is marked outside the range, and two jumps in flight that
/// name the same event share its one `/context`. The scripted server is the weaker oracle; `FocusIntegrationTests` jumps
/// against tuwunel.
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

    /// Two jumps in flight at once that the server answers with the same event share one opening of it: the first sends
    /// `/context`, which the server holds, and the second joins that request in `ContextLoader`'s flights instead of
    /// sending its own; both centre the message once the answer comes.
    @Test func concurrentFocusDateOnTheSameEventSharesOneContextRequest() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "dc")
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(5)))
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(5)))
        let contexts = ClockFreeLatch()
        let controller = room.controller(holdingContextsAt: contexts)
        let id = room.room
        let activity = Activity.tracked()
        let first = activity.root("jump to e4") { await controller.paginate(.focusDate(id, DateRoom.sent(4), .forward)) }
        let second = activity.root("jump to e3") { await controller.paginate(.focusDate(id, DateRoom.sent(3), .forward)) }
        await contexts.untilHeld(atLeast: 1)
        await activity.quiescent()
        let sentWhileBothWaited = contexts.arrivalCount

        // Act
        contexts.open()
        let results = [await first.value, await second.value]
        let asked = await room.fixture.server.requests(.timestamp).count
        let sent = await room.fixture.server.requests(.context).map(DateRoom.pathEvent)

        // Assert
        let landing = DateLanding(event: try room.id(5), role: .island, timestamp: DateRoom.sent(5), range: .withinRange)
        #expect(sentWhileBothWaited == 1)
        #expect(results.map(DateRoom.landing) == [landing, landing])
        #expect(asked == 2)
        #expect(sent == [try room.id(5).rawValue])
    }

    /// A link to an unstored edit of `e25` and a jump the server answers with that edit, both in flight at once, each
    /// send their own `/context`: the link resolves the edit to its original while the jump places the edit as it is,
    /// so `ContextLoader`'s single-flight key keeps the two apart by how they treat edits. Shared, whichever led would
    /// hand the other the wrong placement (the jump would centre `e25`, or the link the edit).
    @Test func linkAndJumpToTheSameUnstoredEditInFlightTogetherEachOpenItThemselves() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "dk", relations: true)
        let edit = try EventId("$dk-edit")
        let next = try EventId("$dk-next")
        let original = try room.id(25)
        let named = room.event(
            edit, type: "m.room.message", at: DateRoom.named.milliseconds,
            content: [
                "msgtype": "m.text", "body": "* changed", "m.new_content": ["msgtype": "m.text", "body": "changed"],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(original.rawValue)],
            ])
        let around = DateRoom.context(around: named, after: [room.message(next, at: DateRoom.nextSent.milliseconds)])
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(naming: edit)))
        await room.fixture.server.script(.context, .body(around))
        await room.fixture.server.script(.context, .body(around))
        let gate = ClockFreeLatch()
        let controller = room.controller(holdingContextsAt: gate)
        let id = room.room
        let activity = Activity.tracked()
        let link = activity.root("link to the edit") { await controller.paginate(.focus(id, edit)) }
        let jump = activity.root("jump to the edit") { await controller.paginate(.focusDate(id, DateRoom.named, .forward)) }
        await gate.untilHeld(atLeast: 1)
        await activity.quiescent()
        let arrivalCount = gate.arrivalCount

        // Act
        gate.open()
        let linked = await link.value
        let jumped = await jump.value
        let sent = await room.fixture.server.requests(.context).map(DateRoom.pathEvent)

        // Assert
        let placement: FocusPlacement? = if case .focused(.placed(let placement)) = linked { placement } else { nil }
        #expect(arrivalCount == 2)
        #expect(placement?.event == original)
        #expect(placement?.role == .main)
        #expect(DateRoom.landing(jumped) == DateLanding(event: next, role: .island, timestamp: DateRoom.nextSent, range: .withinRange))
        #expect(sent == [edit.rawValue, edit.rawValue])
    }

    /// The server names a reaction whose context holds only reactions, and every page forward brings one more reaction:
    /// the jump pages into the island's newer gap until its budget of 10 requests is spent, then centres the server's
    /// event, which is placed, rather than paging on or failing.
    @Test func focusDateThatSpendsItsTenRequestsCentresTheServersEvent() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "db")
        let reaction = try EventId("$db-reaction-1")
        await room.fixture.server.script(.timestamp, .body(["event_id": .string(reaction.rawValue), "origin_server_ts": 1_699_000_000_000]))
        await room.fixture.server.script(.context, .body(room.reactionsOnlyContext(around: reaction)))
        for page in 1...11 {
            await room.fixture.server.script(.messages, .body(room.reactionPage(page)))
        }

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, ServerInstant(milliseconds: 1_699_000_000_000), .forward))
        let pages = await room.fixture.server.requests(.messages)

        // Assert
        let centred: FocusPlacement? = if case .focusedDate(.nothingShownNearby(let placement)) = result { placement } else { nil }
        #expect(centred?.event == reaction)
        #expect(centred?.role == .island)
        #expect(pages.count == 10)
        #expect(pages.map { DateRoom.query(of: $0)["dir"] } == Array(repeating: "f", count: 10))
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

    /// The server names an edit of `e25`, which changes that row instead of showing one: the jump places the edit as it
    /// is (its `/context`, not the original's) and centres the message after it, never the edit, nor the original sent
    /// before the instant.
    @Test func focusDateOnAnEditCentresTheNextShownMessage() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "de", relations: true)
        let edit = try EventId("$de-edit")
        let next = try EventId("$de-next")
        let named = room.event(
            edit, type: "m.room.message", at: DateRoom.named.milliseconds,
            content: [
                "msgtype": "m.text", "body": "* changed", "m.new_content": ["msgtype": "m.text", "body": "changed"],
                "m.relates_to": ["rel_type": "m.replace", "event_id": .string(try room.id(25).rawValue)],
            ])
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(naming: edit)))
        await room.fixture.server.script(.context, .body(DateRoom.context(around: named, after: [room.message(next, at: DateRoom.nextSent.milliseconds)])))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.named, .forward))
        let contexts = await room.fixture.server.requests(.context)

        // Assert
        #expect(DateRoom.landing(result) == DateLanding(event: next, role: .island, timestamp: DateRoom.nextSent, range: .withinRange))
        #expect(contexts.map(DateRoom.pathEvent) == [edit.rawValue])
    }

    /// The server names a reply in the thread of `e25`, which lives in the thread view, not in main: the jump centres the
    /// message after it.
    @Test func focusDateOnAThreadReplyCentresTheNextShownMessage() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "dt", relations: true)
        let reply = try EventId("$dt-reply")
        let next = try EventId("$dt-next")
        let named = room.event(
            reply, type: "m.room.message", at: DateRoom.named.milliseconds,
            content: ["msgtype": "m.text", "body": "in the thread", "m.relates_to": ["rel_type": "m.thread", "event_id": .string(try room.id(25).rawValue)]])
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(naming: reply)))
        await room.fixture.server.script(.context, .body(DateRoom.context(around: named, after: [room.message(next, at: DateRoom.nextSent.milliseconds)])))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.named, .forward))

        // Assert
        #expect(DateRoom.landing(result) == DateLanding(event: next, role: .island, timestamp: DateRoom.nextSent, range: .withinRange))
    }

    /// The server names a message whose `m.reference` points at a reply in the thread of `e25`: its own relation would
    /// show it, but it inherits the reply's thread, so it lives in the thread view and the jump centres the message
    /// after it.
    @Test func focusDateOnAMessageThatJoinsAThreadByReferenceCentresTheNextShownMessage() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "dr", relations: true)
        let reply = try EventId("$dr-reply")
        let reference = try EventId("$dr-reference")
        let next = try EventId("$dr-next")
        let threaded = room.event(
            reply, type: "m.room.message", at: DateRoom.named.milliseconds - 1_000,
            content: ["msgtype": "m.text", "body": "in the thread", "m.relates_to": ["rel_type": "m.thread", "event_id": .string(try room.id(25).rawValue)]])
        let named = room.event(
            reference, type: "m.room.message", at: DateRoom.named.milliseconds,
            content: ["msgtype": "m.text", "body": "about that reply", "m.relates_to": ["rel_type": "m.reference", "event_id": .string(reply.rawValue)]])
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(naming: reference)))
        await room.fixture.server.script(
            .context, .body(DateRoom.context(around: named, before: [threaded], after: [room.message(next, at: DateRoom.nextSent.milliseconds)])))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.named, .forward))

        // Assert
        #expect(DateRoom.landing(result) == DateLanding(event: next, role: .island, timestamp: DateRoom.nextSent, range: .withinRange))
    }

    /// The server names a message of a sender the account ignores, which no window shows: the jump centres the next
    /// message, another sender's.
    @Test func focusDateOnAnIgnoredSendersMessageCentresTheNextShownMessage() async throws {
        // Arrange
        let room = try await DateRoom.make(tag: "di", relations: true)
        let ignored = try UserId("@ignored:server.example")
        let muted = try EventId("$di-muted")
        let next = try EventId("$di-next")
        try await IgnoredUserRows.ignore(ignored, writer: room.fixture.writer)
        let named = room.event(muted, type: "m.room.message", at: DateRoom.named.milliseconds, content: ["msgtype": "m.text", "body": "unwanted"], from: ignored)
        await room.fixture.server.script(.timestamp, .body(room.timestampAnswer(naming: muted)))
        await room.fixture.server.script(.context, .body(DateRoom.context(around: named, after: [room.message(next, at: DateRoom.nextSent.milliseconds)])))

        // Act
        let result = await room.fixture.controller.paginate(.focusDate(room.room, DateRoom.named, .forward))

        // Assert
        #expect(DateRoom.landing(result) == DateLanding(event: next, role: .island, timestamp: DateRoom.nextSent, range: .withinRange))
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

    /// The instant the server names an event at in the tests of events a jump never centres.
    static let named = ServerInstant(milliseconds: 1_699_000_000_000)
    /// When the message after that event was sent, ten seconds later.
    static let nextSent = ServerInstant(milliseconds: 1_699_000_010_000)

    /// The room of `tag`, with the relations index registered (so relations and thread assignments are stored) when
    /// `relations` says so.
    static func make(tag: String, relations: Bool = false) async throws -> DateRoom {
        let projections: [any Projection] = relations ? [RelationsIndex(ownUser: PaginationFixture.me, plaintext: TestPlaintexts())] : []
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: tag, head: 31), projections: projections)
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

    /// A `/timestamp_to_event` answer naming `event`, sent at `named`.
    func timestampAnswer(naming event: EventId) -> JSONValue {
        ["event_id": .string(event.rawValue), "origin_server_ts": .number(JSONNumber(Self.named.milliseconds))]
    }

    /// A `/context` answer around `focus`, with `before` (oldest first) and `after` it.
    static func context(around focus: JSONValue, before: [JSONValue] = [], after: [JSONValue]) -> JSONValue {
        ["event": focus, "events_before": .array(before.reversed()), "events_after": .array(after), "start": "ctx-start", "end": "ctx-end"]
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

    /// Page `page` forward from the reactions' island: one more reaction, from `react-end` (or the previous page's end) to
    /// the next end.
    func reactionPage(_ page: Int) -> JSONValue {
        let target = "$\(fixture.room.tag)e25"
        let reaction = event(
            try! EventId("$db-page-\(page)"), type: "m.reaction", at: 1_699_000_020_000 + Int64(page),
            content: ["m.relates_to": ["rel_type": "m.annotation", "event_id": .string(target), "key": .string("\(page)")]])
        let start = page == 1 ? "react-end" : "react-end-\(page)"
        return ["start": .string(start), "chunk": [reaction], "end": .string("react-end-\(page + 1)")]
    }

    /// A controller over the fixture's store whose `/context` requests wait at `gate` before the scripted server answers.
    func controller(holdingContextsAt gate: ClockFreeLatch) -> PaginationController {
        let sender = HeldContexts(server: fixture.server, gate: gate)
        let account = fixture.schema.store.account
        let settlement = FetchedEventSettlement(account: PaginationFixture.me, payloads: NoStoredPayloads())
        let exchange = PageExchange(
            sender: sender, account: account, writer: fixture.writer, settlement: settlement, anomalies: fixture.anomalies, time: fixture.time)
        let focus = ContextLoader(
            sender: sender, account: account, readers: fixture.readers, writer: fixture.writer, settlement: settlement, time: fixture.time)
        let threads = ThreadLoader(
            sender: sender, account: account, readers: fixture.readers, writer: fixture.writer, settlement: settlement, time: fixture.time)
        return PaginationController(exchange: exchange, readers: fixture.readers, focus: focus, threads: threads)
    }

    /// A text message.
    func message(_ id: EventId, at timestamp: Int64) -> JSONValue {
        event(id, type: "m.room.message", at: timestamp, content: ["msgtype": "m.text", "body": "later"])
    }

    /// An event of `sender`, the room's peer unless given.
    func event(_ id: EventId, type: String, at timestamp: Int64, content: JSONValue, from sender: UserId? = nil) -> JSONValue {
        .object(
            JSONObject(members: [
                JSONObject.Member(key: "event_id", value: .string(id.rawValue)),
                JSONObject.Member(key: "room_id", value: .string(room.rawValue)),
                JSONObject.Member(key: "sender", value: .string(sender?.rawValue ?? "@peer:server.example")),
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

/// The scripted server with every `/context` request held at a gate until the test opens it; the gate's wait is a
/// tracked wait, so a request held there is a parked task to the test's activity.
private struct HeldContexts: RequestSender {
    /// The server that answers.
    let server: ScriptedHomeserver
    /// Where context requests wait.
    let gate: ClockFreeLatch

    /// Sends through the server, after the gate for a context request.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if endpoint is GetEventContext {
            await gate.pass()
        }
        return try await server.send(endpoint, scope: scope, options: options)
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}
