import FabricAPI
import FabricAgentAccess
import FabricCore
@testable import FabricHostKit
import FabricJSON
import FabricMCPRelay
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import Synchronization
import Testing

/// The read tools as they ship (agent access 15.2 to 15.4, 6.4), called over a connection of an approved client against
/// a composed host whose runtime owns Alice's account, its store filled by scripted `/sync` answers:
/// `list_conversations` pages every conversation without gaps or repeats, `read_messages` at a gap asks the owner once
/// to fill it, waits up to 4 seconds and reads the history the fill placed unless the grant hid the room meanwhile, a
/// conversation Alice left is read and
/// described as left, and one she was banned from or only knocked on is neither (15.3, 15.4).
@Suite(.scratchDirectory)
struct ReadToolsCompositionTests {
    /// Forty-five joined conversations at the default page of thirty: the first page holds thirty and a cursor, the
    /// page after it the other fifteen and none, and together they name every conversation once (the breach: the
    /// listing read sixty rows of the room list, kept thirty and said the list ended, so fifteen could never be read).
    @Test func listConversationsPagesEveryConversationWithoutGapsOrRepeats() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-listing")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        let rooms = try (1...45).map { try RoomId("!room\($0):fabric.test") }
        try await world.syncs.answerNext(with: ReadToolsSyncs.joined(rooms, next: "s2"))
        try await world.settle()

        // Act
        let first = await connection.call(5, "list_conversations", "{}")[member: "result"][member: "structuredContent"]
        let cursor = first[member: "next_cursor"]
        let arguments: JSONValue = ["cursor": cursor]
        let second = await connection.call(6, "list_conversations", String(decoding: arguments.encoded(), as: UTF8.self))[member: "result"][
            member: "structuredContent"]
        await world.stop(serving)

        // Assert
        let firstIDs = ReadToolsSyncs.ids(first[member: "conversations"])
        let secondIDs = ReadToolsSyncs.ids(second[member: "conversations"])
        #expect(firstIDs.count == 30)
        #expect(secondIDs.count == 15)
        #expect(second[member: "next_cursor"] == .null)
        #expect(Set(firstIDs + secondIDs) == Set(rooms.map(\.rawValue)))
        #expect(Set(firstIDs).isDisjoint(with: secondIDs))
    }

    /// Alice joins a room whose first sync is limited: the store holds a gap before her m3, and the owner's own prefetch
    /// of it is held unanswered, so nothing else closes it. A read of the latest page asks the owner to fill the gap and
    /// waits for that fill on the injected clock, holding no activity assertion while it waits: it has not answered when
    /// only the fill could have ended its wait, and answers m3 with `older: loading` once 4 seconds pass. A second read while the fill still runs asks for no other
    /// fill and waits the same way, so the owner, which imported no fill before the reads, holds one `sync.fillHistory`
    /// after both (the breach: each read committed a new fill command and answered at once). The listing's preview of
    /// the room names who wrote m3 and when.
    @Test func readMessagesAsksOnceForAGapAndWaitsForItsFill() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-gap")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        world.host.server.hold(ReadToolsSyncs.history)
        try await world.syncs.answerNext(
            with: ReadToolsSyncs.room(joined: true, messages: [ReadToolsSyncs.message("$m3", at: 3, from: "@alice:fabric.test")], limitedAfter: "p-gap", next: "s2"))
        try await world.settle()
        let fillsBefore = try await Self.historyFills(world)

        // Act
        let first = try await Self.read(5, in: world, connection: connection)
        let second = try await Self.read(6, in: world, connection: connection)
        let fills = try await Self.historyFills(world)
        let listed = await connection.call(7, "list_conversations", "{}")[member: "result"][member: "structuredContent"][member: "conversations"]
        await world.stop(serving)

        // Assert
        let preview = ReadToolsSyncs.first(listed)[member: "last_message"]
        #expect(preview[member: "sender"] == "@alice:fabric.test")
        #expect(preview[member: "at"] == .number(JSONNumber(1_793_005_380_000)))
        #expect(fillsBefore == 0)
        #expect(first.beforeTheWait == nil)
        #expect(first.assertedWhileWaiting == false)
        #expect(ReadToolsSyncs.ids(first.answer[member: "messages"]) == ["$m3"])
        #expect(first.answer[member: "older"] == "loading")
        #expect(second.beforeTheWait == nil)
        #expect(second.assertedWhileWaiting == false)
        #expect(second.answer[member: "older"] == "loading")
        #expect(fills == 1)
    }

    /// A read at a gap is charged at the server-read rate, since its fill asks the user's server (agent access 12.1; row 1
    /// of the review of programs and links, 2026-11-17). With the client's ten server reads spent on people searches, a
    /// read of the latest page at the gap answers `rate_limited` at once and asks for no fill. The breach: the fill was
    /// charged as a store read only, so a program could make the server page history 600 times a minute.
    @Test func readAtAGapIsChargedAtTheServerReadRate() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-gap-rate")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        world.host.server.hold(ReadToolsSyncs.history)
        world.host.server.answerAlways(RequestPattern(.post, "/_matrix/client/v3/user_directory/search"), with: .response(.ok(["results": [], "limited": false])))
        try await world.syncs.answerNext(
            with: ReadToolsSyncs.room(joined: true, messages: [ReadToolsSyncs.message("$m3", at: 3, from: "@alice:fabric.test")], limitedAfter: "p-gap", next: "s2"))
        try await world.settle()
        var searches: [JSONValue] = []
        for id in 0..<10 {
            searches.append(await connection.call(10 + id, "search_people", #"{"query":"zed"}"#)[member: "result"])
        }

        // Act
        let read = try await Self.read(30, in: world, connection: connection)
        let fills = try await Self.historyFills(world)
        await world.stop(serving)

        // Assert
        #expect(searches.allSatisfy { $0[member: "isError"] != true }, "\(searches)")
        let refused = String(decoding: (read.beforeTheWait ?? .null).encoded(), as: UTF8.self)
        #expect(refused.contains("rate_limited"), "\(refused)")
        #expect(fills == 0)
    }

    /// The same gap, the owner's request for it held: a read asks for the fill and waits; once the server answers that
    /// request with m1 and m2 and the start of the room, the read answers at once, before its 4 seconds pass, with the
    /// page the fill placed: m1, m2 and m3 (the breach: the read answered m3 alone at once and never read the history
    /// its fill placed).
    @Test func readMessagesAnswersWithTheHistoryItsFillPlaced() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-fill")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        world.host.server.hold(ReadToolsSyncs.history)
        try await world.syncs.answerNext(
            with: ReadToolsSyncs.room(joined: true, messages: [ReadToolsSyncs.message("$m3", at: 3, from: "@alice:fabric.test")], limitedAfter: "p-gap", next: "s2"))
        try await world.settle()
        let answered = Mutex<JSONValue?>(nil)
        let call = world.manual.activity.root("test.read") {
            let answer = await connection.call(5, "read_messages", #"{"conversation":"!room:fabric.test"}"#)
            answered.withLock { $0 = answer }
        }
        try await world.settle()
        let beforeTheFill = answered.withLock { $0 }

        // Act
        let older: JSONValue = ["chunk": [ReadToolsSyncs.paged("$m2", at: 2), ReadToolsSyncs.paged("$m1", at: 1)], "start": "p-gap"]
        world.host.server.enqueue(.response(.json(status: 200, older)), for: ReadToolsSyncs.history)
        world.host.server.release(ReadToolsSyncs.history)
        try await world.settle()
        let page = answered.withLock { $0 }?[member: "result"][member: "structuredContent"]
        await connection.connection.close(.clientExited)
        await call.value
        await world.stop(serving)

        // Assert
        #expect(beforeTheFill == nil)
        #expect(ReadToolsSyncs.ids(page?[member: "messages"] ?? .null) == ["$m1", "$m2", "$m3"])
    }

    /// The same gap in an encrypted room, the client's grant including encrypted conversations: a read asks for the
    /// fill and waits; the user then turns "Include encrypted conversations" off, and the wait ends either way: the
    /// server answers the fill with m1, m2 and the start of the room, or the read's 4 seconds pass with the fill still
    /// held. The read applies the grant as it is after its wait and answers `conversation_not_found`, as a new call would
    /// (4.6, 4.10; the breach: the read checked the grant only when it began, and answered the encrypted room's
    /// messages, with the history its fill placed or with the page read before the wait and `older: loading`, after the
    /// grant hid it).
    @Test(arguments: [FillWaitEnd.fillAnswered, .waitRanOut])
    func readMessagesAppliesAGrantNarrowedDuringItsFillWait(end: FillWaitEnd) async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-narrowed")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        world.host.server.hold(ReadToolsSyncs.history)
        try await world.syncs.answerNext(
            with: ReadToolsSyncs.room(
                joined: true, messages: [ReadToolsSyncs.encryption, ReadToolsSyncs.message("$m3", at: 3, from: "@alice:fabric.test")], limitedAfter: "p-gap",
                next: "s2"))
        try await world.settle()
        let answered = Mutex<JSONValue?>(nil)
        let call = world.manual.activity.root("test.read") {
            let answer = await connection.call(5, "read_messages", #"{"conversation":"!room:fabric.test"}"#)
            answered.withLock { $0 = answer }
        }
        try await world.settle()
        let beforeTheNarrowing = answered.withLock { $0 }

        // Act
        let narrowed = await world.send(
            "setAgentGrantOptions",
            ["client": .string(CompositionWorld.client), "account": .string(world.account.rawValue), "options": ["encrypted": "excluded"]])
        try await world.settle()
        switch end {
        case .fillAnswered:
            let older: JSONValue = ["chunk": [ReadToolsSyncs.paged("$m2", at: 2), ReadToolsSyncs.paged("$m1", at: 1)], "start": "p-gap"]
            world.host.server.enqueue(.response(.json(status: 200, older)), for: ReadToolsSyncs.history)
            world.host.server.release(ReadToolsSyncs.history)
        case .waitRanOut:
            await world.manual.advance(by: .seconds(4))
        }
        try await world.settle()
        let answer = answered.withLock { $0 }?[member: "result"] ?? .null
        await connection.connection.close(.clientExited)
        await call.value
        await world.stop(serving)

        // Assert
        #expect(narrowed[member: "ok"] == true)
        #expect(beforeTheNarrowing == nil)
        #expect(ReadToolsSyncs.errorCode(answer) == "conversation_not_found")
        #expect(ReadToolsSyncs.ids(answer[member: "structuredContent"][member: "messages"]).isEmpty)
    }

    /// How a read's history-fill wait ends: the server answers the held fill, or the read's 4 seconds pass with the
    /// fill still held.
    enum FillWaitEnd: String, Sendable, CustomTestStringConvertible {
        /// The server answers the fill with m1, m2 and the start of the room.
        case fillAnswered
        /// The injected clock passes the read's 4-second wait; the fill stays held.
        case waitRanOut

        /// The case's name.
        var testDescription: String { rawValue }
    }

    /// Calls `read_messages` for the latest page of `!room` as request `id` in a tracked task, settles the host, notes
    /// whether the call answered then and whether an agent access call's activity assertion was held (the host's last
    /// `activity` event of that work had begun it), moves the injected clock past the read's 4-second fill wait, settles
    /// again and answers the call's structured content. A call still unanswered then has its connection closed, so the test fails
    /// rather than waits.
    private static func read(_ id: Int, in world: CompositionWorld, connection: InProcessClient) async throws -> (
        beforeTheWait: JSONValue?, assertedWhileWaiting: Bool, answer: JSONValue
    ) {
        let answered = Mutex<JSONValue?>(nil)
        let call = world.manual.activity.root("test.read") {
            let answer = await connection.call(id, "read_messages", #"{"conversation":"!room:fabric.test"}"#)
            answered.withLock { $0 = answer }
        }
        try await world.settle()
        let before = answered.withLock { $0 }
        let asserted = world.host.lines.events(named: "activity").last { $0[member: "work"] == "agentAccessCall" }?[member: "state"] == "begun"
        await world.manual.advance(by: .seconds(4))
        try await world.settle()
        if answered.withLock({ $0 }) == nil {
            await connection.connection.close(.clientExited)
        }
        await call.value
        return (before, asserted, answered.withLock { $0 }?[member: "result"][member: "structuredContent"] ?? .null)
    }

    /// The owner's live `sync.fillHistory` intents.
    private static func historyFills(_ world: CompositionWorld) async throws -> Int {
        let answer = await world.send("probe", ["probe": "intents", "account": .string(world.account.rawValue)])
        guard case .array(let intents) = answer[member: "result"][member: "intents"] else {
            return -1
        }
        return intents.filter { $0[member: "kind"] == "sync.fillHistory" }.count
    }

    /// Alice leaves a room after Bob's last message there: `get_conversation` describes it as left with its last known
    /// state, and `read_messages` reads that message, where both answered `conversation_not_found` before.
    @Test func leftConversationIsDescribedAndRead() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-left")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        try await world.syncs.answerNext(with: ReadToolsSyncs.room(joined: true, messages: [ReadToolsSyncs.message("$m1", at: 1)], next: "s2"))
        try await world.settle()
        try await world.syncs.answerNext(with: ReadToolsSyncs.left(next: "s3"))
        try await world.settle()

        // Act
        let described = await connection.call(5, "get_conversation", #"{"conversation":"!room:fabric.test"}"#)[member: "result"]
        let read = await connection.call(6, "read_messages", #"{"conversation":"!room:fabric.test"}"#)[member: "result"]
        await world.stop(serving)

        // Assert
        #expect(described[member: "isError"] != .bool(true))
        #expect(described[member: "structuredContent"][member: "membership"] == "left")
        #expect(described[member: "structuredContent"][member: "unread"][member: "messages"] != .null)
        #expect(read[member: "isError"] != .bool(true))
        #expect(ReadToolsSyncs.ids(read[member: "structuredContent"][member: "messages"]).contains("$m2"))
    }

    /// Bob bans Alice from a room after his last message there. A banned room is not a left one: `get_conversation`
    /// answers `conversation_not_found`, as for any room the user is not in (15.3), and `read_messages`, which reads
    /// joined and left rooms (15.4), `not_in_conversation` from its room gate (the breach: the resolver named the room
    /// left, and `get_conversation` described it as joined).
    @Test func bannedConversationIsNeitherDescribedNorRead() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-banned")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        try await world.syncs.answerNext(with: ReadToolsSyncs.room(joined: true, messages: [ReadToolsSyncs.message("$m1", at: 1)], next: "s2"))
        try await world.settle()
        try await world.syncs.answerNext(with: ReadToolsSyncs.banned(next: "s3"))
        try await world.settle()

        // Act
        let described = await connection.call(5, "get_conversation", #"{"conversation":"!room:fabric.test"}"#)[member: "result"]
        let read = await connection.call(6, "read_messages", #"{"conversation":"!room:fabric.test"}"#)[member: "result"]
        await world.stop(serving)

        // Assert
        #expect(ReadToolsSyncs.errorCode(described) == "conversation_not_found")
        #expect(ReadToolsSyncs.errorCode(read) == "not_in_conversation")
    }

    /// Alice knocks on Bob's knock-only room, which she never joined. A room she only asked to join is not a left one:
    /// `get_conversation` answers `conversation_not_found` (15.3) and `read_messages` `not_in_conversation` from its room
    /// gate (15.4).
    @Test func knockedConversationIsNeitherDescribedNorRead() async throws {
        // Arrange
        let world = try await CompositionWorld.start(named: "read-tools-knocked")
        let serving = try await world.serve()
        let connection = try await world.approvedConnection(on: serving, scope: "read").client
        try await world.syncs.answerNext(with: ReadToolsSyncs.knocked(next: "s2"))
        try await world.settle()

        // Act
        let described = await connection.call(5, "get_conversation", #"{"conversation":"!knock:fabric.test"}"#)[member: "result"]
        let read = await connection.call(6, "read_messages", #"{"conversation":"!knock:fabric.test"}"#)[member: "result"]
        await world.stop(serving)

        // Assert
        #expect(ReadToolsSyncs.errorCode(described) == "conversation_not_found")
        #expect(ReadToolsSyncs.errorCode(read) == "not_in_conversation")
    }
}

/// The scripted `/sync` answers of the read tools' tests: Bob's room `!room` (Alice joined) and its messages.
enum ReadToolsSyncs {
    /// The room.
    static let room = "!room:fabric.test"
    /// The room's `/messages` requests, which the owner's history pages send.
    static let history = RequestPattern(.get, "/_matrix/client/v3/rooms/%21room%3Afabric.test/messages")

    /// A `/sync` joining each of `rooms`, created by Bob, with Alice joined and no message.
    static func joined(_ rooms: [RoomId], next: String) -> JSONValue {
        let members = rooms.map { room in JSONObject.Member(key: JSONKey(room.rawValue), value: joinedRoom(room.rawValue, timeline: [], limited: false, previous: nil)) }
        return ["next_batch": .string(next), "rooms": ["join": .object(JSONObject(members: members))]]
    }

    /// A `/sync` joining `!room` with `messages`, limited after the token `limitedAfter` when given.
    static func room(joined: Bool, messages: [JSONValue], limitedAfter previous: String? = nil, next: String) -> JSONValue {
        let section = joinedRoom(room, timeline: messages, limited: previous != nil, previous: previous)
        return ["next_batch": .string(next), "rooms": ["join": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(room), value: section)]))]]
    }

    /// Bob's `m.room.encryption`, as a timeline state event of `!room`.
    static let encryption: JSONValue = [
        "type": "m.room.encryption", "state_key": "", "sender": "@bob:fabric.test", "event_id": "$encryption", "origin_server_ts": 1_793_005_260_000,
        "content": ["algorithm": "m.megolm.v1.aes-sha2"],
    ]

    /// A `/sync` in which Bob writes `$m2` in `!room` and Alice then leaves it.
    static func left(next: String) -> JSONValue {
        out(membership: "leave", by: "@alice:fabric.test", next: next)
    }

    /// A `/sync` in which Bob writes `$m2` in `!room` and then bans Alice from it.
    static func banned(next: String) -> JSONValue {
        out(membership: "ban", by: "@bob:fabric.test", next: next)
    }

    /// A `/sync` whose leave section holds `!room` with Bob's `$m2` and then Alice's member event `membership`, sent by
    /// `sender`, over her join.
    private static func out(membership: String, by sender: String, next: String) -> JSONValue {
        let member: JSONValue = [
            "type": "m.room.member", "state_key": "@alice:fabric.test", "sender": .string(sender), "event_id": "$alice-out",
            "origin_server_ts": 1_793_005_400_000, "content": ["membership": .string(membership)], "unsigned": ["prev_content": ["membership": "join"]],
        ]
        return [
            "next_batch": .string(next),
            "rooms": [
                "leave": .object(JSONObject(members: [JSONObject.Member(key: JSONKey(room), value: ["timeline": ["events": [message("$m2", at: 2), member], "limited": false]])]))
            ],
        ]
    }

    /// A `/sync` whose knock section holds Bob's knock-only `!knock`, which Alice never joined: its creation, its join
    /// rule and her knock, as stripped state.
    static func knocked(next: String) -> JSONValue {
        let stripped: [JSONValue] = [
            ["type": "m.room.create", "state_key": "", "sender": "@bob:fabric.test", "content": ["creator": "@bob:fabric.test", "room_version": "10"]],
            ["type": "m.room.join_rules", "state_key": "", "sender": "@bob:fabric.test", "content": ["join_rule": "knock"]],
            ["type": "m.room.member", "state_key": "@alice:fabric.test", "sender": "@alice:fabric.test", "content": ["membership": "knock"]],
        ]
        return ["next_batch": .string(next), "rooms": ["knock": ["!knock:fabric.test": ["knock_state": ["events": .array(stripped)]]]]]
    }

    /// The code an error result's text starts with; `nil` for a result that is not an error.
    static func errorCode(_ result: JSONValue) -> String? {
        guard result[member: "isError"] == .bool(true), case .string(let text) = first(result[member: "content"])[member: "text"] else {
            return nil
        }
        return String(text.prefix { $0.isLetter || $0 == "_" })
    }

    /// A joined room's section: Bob's creation and Alice's join as state, then `timeline`.
    static func joinedRoom(_ id: String, timeline: [JSONValue], limited: Bool, previous: String?) -> JSONValue {
        var section: [JSONObject.Member] = [JSONObject.Member(key: "events", value: .array(timeline)), JSONObject.Member(key: "limited", value: .bool(limited))]
        if let previous {
            section.append(JSONObject.Member(key: "prev_batch", value: .string(previous)))
        }
        return [
            "state": [
                "events": [
                    [
                        "type": "m.room.create", "state_key": "", "sender": "@bob:fabric.test", "event_id": .string("$create-\(id)"),
                        "origin_server_ts": 1_793_005_200_000, "content": ["creator": "@bob:fabric.test", "room_version": "10"],
                    ],
                    [
                        "type": "m.room.member", "state_key": "@alice:fabric.test", "sender": "@alice:fabric.test", "event_id": .string("$alice-\(id)"),
                        "origin_server_ts": 1_793_005_200_000, "content": ["membership": "join"],
                    ],
                ]
            ],
            "timeline": .object(JSONObject(members: section)),
        ]
    }

    /// `sender`'s text message `id` (Bob's by default), the `minute`th after the room was made.
    static func message(_ id: String, at minute: Int64, from sender: String = "@bob:fabric.test") -> JSONValue {
        [
            "type": "m.room.message", "sender": .string(sender), "event_id": .string(id), "origin_server_ts": .number(JSONNumber(1_793_005_200_000 + minute * 60_000)),
            "content": ["msgtype": "m.text", "body": .string("message \(id)")],
        ]
    }

    /// Bob's text message `id` as a `/messages` page carries it, with its room.
    static func paged(_ id: String, at minute: Int64) -> JSONValue {
        guard case .object(var members) = message(id, at: minute) else {
            return .null
        }
        members["room_id"] = .string(room)
        return .object(members)
    }

    /// The first element of an array, `null` for anything else.
    static func first(_ value: JSONValue) -> JSONValue {
        guard case .array(let elements) = value, let first = elements.first else {
            return .null
        }
        return first
    }

    /// The `id` of each element of an array of objects.
    static func ids(_ value: JSONValue) -> [String] {
        guard case .array(let elements) = value else {
            return []
        }
        return elements.compactMap { element in
            guard case .string(let id) = element[member: "id"] else {
                return nil
            }
            return id
        }
    }
}
