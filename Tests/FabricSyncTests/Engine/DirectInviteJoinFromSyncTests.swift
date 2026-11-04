import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// The sync half of a direct invite another client of the user accepts (DC 9.5; spec "Direct Messaging"): the stream
/// first delivers the invite, whose own member event carries `is_direct`, then the join that replaces it, and the
/// commit that applies the join queues the one `m.direct` edit listing the room under its inviter. The engine runs on
/// a manual clock against a scripted server, so the two responses arrive in order with no wall-clock wait; the
/// integration test against tuwunel (`DirectInviteTests`) adds the server's long polls and the edit's round trip.
@Suite(.scratchDirectory)
struct DirectInviteJoinFromSyncTests {
    /// The direct room.
    static let room = "!dm:example.org"
    /// The inviter.
    static let bob = "@bob:example.org"

    /// The invite, then the join another client made: the join's commit queues exactly one `m.direct` addition of the
    /// room under Bob, and the user is joined.
    @Test func streamDeliveredJoinOfDirectInviteQueuesOneDirectListing() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.invite(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(Self.join(nextBatch: "s2")))
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s2")))
        let time = local.time
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(), stop: stop)
        let room = try RoomId(Self.room)
        let bob = try UserId(Self.bob)
        let document = SharedDocumentKey.globalAccountData(try EventType("m.direct"))
        let facts = RoomFacts(account: LocalEngine.me)

        // Act
        let run = time.activity.throwingRoot("sync.engine") { try await engine.run() }
        await time.settle()
        stop.request(.terminating)
        let reason = try await run.value
        let edits = try await local.read { snapshot throws(StoreFailure) in try SharedDocumentPending.edits(for: document, in: snapshot) }
        let membership = try await local.read { snapshot throws(StoreFailure) in try facts.ownMembership(of: room, in: snapshot) }
        let sinces = local.server.requests.map { $0.since?.rawValue }

        // Assert
        #expect(edits == [.direct(.add(bob, room))])
        #expect(membership == .known(.joined))
        #expect(Array(sinces.prefix(3)) == [nil, "s1", "s2"] as [String?])
        #expect(reason == .terminating)
    }

    /// The whole of a direct invite another client of the user accepted, end to end on the scripted server: the stream
    /// delivers the invite and then the join, the join's commit queues the `m.direct` edit, the intent engine runs it
    /// (it reads the server's `m.direct`, absent, writes exactly the room under Bob and reads it back), and the next sync
    /// brings the server's document back as account data. Then no edit is pending, no intent of the edit is left, the
    /// synced `m.direct` lists the room under Bob, and the lookup half of `openDM(bob)` finds the room instead of
    /// creating a second chat. Every step is a scripted answer or a commit, so nothing waits on a clock.
    @Test func directInviteAcceptedElsewhereIsWrittenToTheServerAndFoundByTheDirectLookup() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        local.server.answer(since: nil, with: .body(Self.invite(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(Self.join(nextBatch: "s2")))
        let time = local.time
        let stop = SyncStopSwitch()
        let engine = SyncEngine(parts: local.parts(), stop: stop)
        let room = try RoomId(Self.room)
        let bob = try UserId(Self.bob)
        let me = LocalEngine.me
        let document = SharedDocumentKey.globalAccountData(try EventType("m.direct"))
        let path = "/_matrix/client/v3/user/\(me.rawValue)/account_data/m.direct"
        let intents = IntentEngine(
            writer: local.writer, readers: local.readers, feed: local.feed, kinds: local.kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)

        // Act
        let run = time.activity.throwingRoot("sync.engine") { try await engine.run() }
        await time.settle()
        let queued = try await local.read { snapshot throws(StoreFailure) in try SharedDocumentPending.edits(for: document, in: snapshot) }
        _ = try await intents.runUntilQuiescent()
        let written = try #require(local.server.accountData("m.direct", of: me))
        let echo = #"{"type":"m.direct","content":\#(String(decoding: JSONValue.object(written).encoded(), as: UTF8.self))}"#
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", accountData: [echo])))
        await time.settle()
        stop.request(.terminating)
        let reason = try await run.value
        await intents.stop()
        let pending = try await local.read { snapshot throws(StoreFailure) in try SharedDocumentPending.edits(for: document, in: snapshot) }
        let editsLeft = try await local.read { snapshot throws(StoreFailure) in try snapshot.query(DirectEditIntents.live, NoBindings()) }
        let found = try await local.read { snapshot throws(StoreFailure) in try DirectRooms.existing(with: bob, account: me, presence: .joined, in: snapshot) }

        // Assert
        #expect(queued == [.direct(.add(bob, room))])
        #expect(written == JSONObject(members: [JSONObject.Member(key: JSONKey(Self.bob), value: [.string(Self.room)])]))
        #expect(local.server.accountDataRequests == ["GET \(path)", "PUT \(path)", "GET \(path)"])
        #expect(pending.isEmpty)
        #expect(editsLeft == [0])
        #expect(found == .existing(room))
        #expect(local.server.requests.map { $0.since?.rawValue } == [nil, "s1", "s2", "s3"] as [String?])
        #expect(reason == .terminating)
    }

    /// A response inviting the user to the room, the own member event sent by Bob with `is_direct`.
    static func invite(nextBatch: String) -> [UInt8] {
        let stripped = [
            #"{"type":"m.room.create","state_key":"","sender":"\#(bob)","content":{"room_version":"11","creator":"\#(bob)"}}"#,
            #"{"type":"m.room.member","state_key":"\#(bob)","sender":"\#(bob)","content":{"membership":"join"}}"#,
            #"{"type":"m.room.member","state_key":"\#(LocalEngine.me.rawValue)","sender":"\#(bob)","content":{"membership":"invite","is_direct":true}}"#,
        ]
        return Array(
            #"{"next_batch":"\#(nextBatch)","to_device":{"events":[]},"account_data":{"events":[]},"rooms":{"invite":{"\#(room)":{"invite_state":{"events":[\#(stripped.joined(separator: ","))]}}}}}"#
                .utf8)
    }

    /// A response joining the user to the room, the join in the timeline and in the state after it.
    static func join(nextBatch: String) -> [UInt8] {
        let me = LocalEngine.me.rawValue
        let bobJoin = SyntheticSync.state("$bob_dm", type: "m.room.member", key: bob, sender: bob, content: #"{"membership":"join"}"#)
        let ownJoin = SyntheticSync.ownJoin(of: room, user: me)
        let state = SyntheticSync.baseState(room: room, creator: bob, encrypted: false) + [bobJoin, ownJoin]
        return SyntheticSync.response(nextBatch: nextBatch, joined: [SyntheticSync.room(room, state: state, timeline: [ownJoin])])
    }
}

/// How many shared-document edits have a row: a succeeded edit's row goes, a live or failed one stays.
private enum DirectEditIntents: StoreQuery {
    /// Every row of the edit kinds.
    case live

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind LIKE 'sync.sharedDocumentEdit%'" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
