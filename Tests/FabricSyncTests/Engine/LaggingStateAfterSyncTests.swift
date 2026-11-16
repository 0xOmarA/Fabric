import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// The stream over the answer tuwunel gave member B before a guest's message went undecryptable
/// (`GuestVerificationSystemTests`, DC 6.10): the guest's join in the room's timeline, and a `state_after` taken from the
/// room's state before the join (tuwunel answers a long poll the join woke before it sets the room's current state), so it
/// lists no member event. Nothing later has to repeat the join, and B encrypted its next message to itself alone. The
/// room now waits for a state refresh (`sync.refreshRoomState`, state coverage `stale`), which decides the recipients.
@Suite(.scratchDirectory)
struct LaggingStateAfterSyncTests {
    /// The account joined an encrypted room with Alice, with a complete member list (its block carries the create
    /// event, D24). After the answer that carries the guest's join only in its timeline, the list reads partial, the
    /// state stale and the room's refresh is queued, so the next encrypted send waits for it, and the joined members are
    /// still the two the state names.
    @Test func aJoinOnlyTheTimelineCarriesLeavesTheMemberListPartial() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state =
            SyntheticSync.baseState(room: Self.room, creator: Self.alice, encrypted: true)
            + [
                SyntheticSync.state("$alice_join", type: "m.room.member", key: Self.alice, sender: Self.alice, content: #"{"membership":"join"}"#),
                SyntheticSync.ownJoin(of: Self.room, user: me),
            ]
        let joined = SyntheticSync.room(Self.room, state: state, timeline: [SyntheticSync.message("$hello", sender: me, body: "hello")])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [joined])))
        try await local.apply(through: "s2")
        let beforeTheJoin = try await Self.coverage(local)
        let guestJoin = SyntheticSync.state(
            "$guest_join", type: "m.room.member", key: Self.guest, sender: Self.guest, content: #"{"membership":"join","displayname":"Ada"}"#)
        let encryption = SyntheticSync.state(
            "$encryption_lag_example.org", type: "m.room.encryption", key: "", sender: Self.alice, content: #"{"algorithm":"m.megolm.v1.aes-sha2"}"#)
        let lagging = SyntheticSync.room(Self.room, state: [encryption], timeline: [guestJoin])
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [lagging])))

        // Act
        try await local.apply(through: "s3")
        let afterTheJoin = try await Self.coverage(local)
        let members = try await Self.joinedMembers(of: Self.room, local)
        let refreshes = try await Self.refreshes(local)

        // Assert
        #expect(beforeTheJoin == "2|2")
        #expect(afterTheJoin == "1|3")
        #expect(members == 2)
        #expect(refreshes == [Self.room])
    }

    /// The same answer with an `m.room.history_visibility` of `joined` in the timeline and a `state_after` without it, in
    /// a room whose visibility is `shared`: the member list stays complete, the state is stale and the room's refresh is
    /// queued, so no key is shared under the old visibility.
    @Test func aHistoryVisibilityOnlyTheTimelineCarriesQueuesTheRoomsRefresh() async throws {
        // Arrange
        let local = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state =
            SyntheticSync.baseState(room: Self.room, creator: Self.alice, encrypted: true)
            + [
                SyntheticSync.state("$alice_join", type: "m.room.member", key: Self.alice, sender: Self.alice, content: #"{"membership":"join"}"#),
                SyntheticSync.ownJoin(of: Self.room, user: me),
            ]
        let joined = SyntheticSync.room(Self.room, state: state, timeline: [SyntheticSync.message("$hello", sender: me, body: "hello")])
        local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
        local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [joined])))
        try await local.apply(through: "s2")
        let before = try await Self.coverage(local)
        let changed = SyntheticSync.state(
            "$visibility_changed", type: "m.room.history_visibility", key: "", sender: Self.alice, content: #"{"history_visibility":"joined"}"#)
        let lagging = SyntheticSync.room(Self.room, state: [], timeline: [changed])
        local.server.answer(since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [lagging])))

        // Act
        try await local.apply(through: "s3")
        let after = try await Self.coverage(local)
        let refreshes = try await Self.refreshes(local)

        // Assert
        #expect(before == "2|2")
        #expect(after == "2|3")
        #expect(refreshes == [Self.room])
    }

    /// The same answer with another state change in the timeline and a `state_after` without it: tuwunel 1.9.3 tears
    /// its answer for these types too (`Tests/Peers/proxy/longpoll.py`, "power levels, the canonical alias and creation
    /// state"), and nothing later repeats the event. The room's refresh is queued so the server's settled state replaces
    /// the old one, and the state keeps its coverage, so no send waits for it. The same change carried in `state_after`
    /// too queues nothing.
    @Test(arguments: OtherStateChange.all)
    func anotherStateChangeOnlyTheTimelineCarriesQueuesTheRoomsRefresh(_ change: OtherStateChange) async throws {
        // Arrange
        let torn = try await LocalEngine.make()
        let whole = try await LocalEngine.make()
        let me = LocalEngine.me.rawValue
        let state =
            SyntheticSync.baseState(room: Self.room, creator: Self.alice, encrypted: true)
            + [
                SyntheticSync.state("$alice_join", type: "m.room.member", key: Self.alice, sender: Self.alice, content: #"{"membership":"join"}"#),
                SyntheticSync.ownJoin(of: Self.room, user: me),
            ]
        let joined = SyntheticSync.room(Self.room, state: state, timeline: [SyntheticSync.message("$hello", sender: me, body: "hello")])
        let changed = SyntheticSync.state("$changed", type: change.type, key: "", sender: Self.alice, content: change.content)
        for local in [torn, whole] {
            local.server.answer(since: nil, with: .body(SyntheticSync.response(nextBatch: "s1")))
            local.server.answer(since: "s1", with: .body(SyntheticSync.response(nextBatch: "s2", joined: [joined])))
            try await local.apply(through: "s2")
        }
        let before = try await Self.coverage(torn)
        torn.server.answer(
            since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [SyntheticSync.room(Self.room, state: [], timeline: [changed])])))
        whole.server.answer(
            since: "s2", with: .body(SyntheticSync.response(nextBatch: "s3", joined: [SyntheticSync.room(Self.room, state: [changed], timeline: [changed])])))

        // Act
        try await torn.apply(through: "s3")
        try await whole.apply(through: "s3")
        let after = try await Self.coverage(torn)
        let refreshes = try await Self.refreshes(torn)
        let wholeRefreshes = try await Self.refreshes(whole)

        // Assert
        #expect(before == "2|2")
        #expect(after == "2|2")
        #expect(refreshes == [Self.room])
        #expect(wholeRefreshes == [])
    }

    /// The same answer for a room whose delta goes to state parts (`PartedDeltaScript`'s budget; under the standard one
    /// a room's delta does past 100 events or 128 KiB, DC 6.4 step 5a): 7 new members in `state_after`, which the parts
    /// write 3, 3 and 1 at a time (EI tracks them part by part), and the guest's join only in the timeline. The final
    /// part finds the list partial, which the first part marked, and the coverage kept from before the parts, complete,
    /// comes back partial, the state is stale and the room's refresh is queued; the guest is not among the 18 joined
    /// members the state names.
    @Test func aJoinOnlyTheTimelineCarriesInADeltaAppliedInPartsLeavesTheMemberListPartial() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let local = try await LocalEngine.make()
        script.install(on: local.server)
        try await local.apply(through: "s2", budget: script.budget)
        let beforeTheDelta = try await script.coverage(local)
        local.server.answer(since: "s2", with: .body(script.delta(members: 7, joinOnlyInTimeline: Self.guest)))
        let subscription = local.feed.subscribeToEveryCommit()

        // Act
        try await local.apply(through: "s3", budget: script.budget)
        let tracked = subscription.drain().map { record in record.changes.scopes(of: .trust).filter { if case .user = $0 { true } else { false } }.count }
        let afterTheDelta = try await script.coverage(local)
        let members = try await Self.joinedMembers(of: script.room, local)
        let refreshes = try await Self.refreshes(local)

        // Assert
        #expect(tracked.filter { $0 > 0 } == [3, 3, 1])
        #expect(beforeTheDelta == "2|2")
        #expect(afterTheDelta == "1|3")
        #expect(members == 18)
        #expect(refreshes == [script.room])
    }

    /// An engine stopped after the first state part of a consistent delta, and the response requested again carries
    /// the room whole with 2 new members and the guest's join only in the timeline: the whole room's application takes
    /// the coverage the parts kept, complete, and leaves the list partial and the state stale.
    @Test func aJoinOnlyTheTimelineCarriesInADeltaDeliveredWholeAfterAStopBetweenPartsLeavesTheMemberListPartial() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let local = try await LocalEngine.make()
        script.install(on: local.server)
        try await local.apply(through: "s2", budget: script.budget)
        local.server.answer(since: "s2", with: .body(script.delta(members: 7)))
        let killed = try await script.stopAfterFirstPart(local)

        // Act
        local.server.answer(since: "s2", with: .body(script.delta(members: 2, joinOnlyInTimeline: Self.guest)))
        try await local.apply(through: "s3", budget: script.budget)
        let actual = try await script.coverage(local)

        // Assert
        #expect(killed == PartedDeltaKill(position: "s2", coverage: "1|2", end: .endedFirst(.success(.terminating))))
        #expect(actual == "1|3")
    }

    /// A delta applied in state parts whose `state_after` agrees with its timeline, with the room summary's
    /// `m.joined_member_count`: 18, the joined members the list holds after every part, keeps the coverage from before
    /// the parts complete; 19, one the list lacks (a server that left a member event out, DC 6.10 "Lazy loading on
    /// incremental syncs"), brings it back partial.
    @Test func aJoinedCountAboveTheListInADeltaAppliedInPartsLeavesTheMemberListPartial() async throws {
        // Arrange
        let script = PartedDeltaScript()
        let matching = try await LocalEngine.make()
        let short = try await LocalEngine.make()
        script.install(on: matching.server)
        script.install(on: short.server)
        try await matching.apply(through: "s2", budget: script.budget)
        try await short.apply(through: "s2", budget: script.budget)
        matching.server.answer(since: "s2", with: .body(script.delta(members: 7, joinedCount: 18)))
        short.server.answer(since: "s2", with: .body(script.delta(members: 7, joinedCount: 19)))

        // Act
        try await matching.apply(through: "s3", budget: script.budget)
        try await short.apply(through: "s3", budget: script.budget)
        let kept = try await script.coverage(matching)
        let lowered = try await script.coverage(short)

        // Assert
        #expect(kept == "2|2")
        #expect(lowered == "1|2")
    }

    /// The room.
    private static let room = "!lag:example.org"
    /// The room's creator.
    private static let alice = "@alice:example.org"
    /// The guest who joins.
    private static let guest = "@guest:example.org"

    /// The joined members the store holds in `room`.
    private static func joinedMembers(of room: String, _ local: LocalEngine) async throws -> Int64 {
        let room = try RoomId(room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalJoinedCount.ofRoom, room.rawValue).first ?? 0 }
    }

    /// The rooms of the `sync.refreshRoomState` intents, oldest first.
    private static func refreshes(_ local: LocalEngine) async throws -> [String] {
        try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LaggingRefreshQuery.all, NoBindings()).map(\.room) }
    }

    /// The room's coverage codes, `member|state`.
    private static func coverage(_ local: LocalEngine) async throws -> String? {
        let room = try RoomId(Self.room)
        return try await local.read { snapshot throws(StoreFailure) in try snapshot.query(LocalCoverage.ofRoom, room.rawValue).first }
    }
}

/// A state change other than a member or the history visibility, as the room's timeline carries it.
struct OtherStateChange: Sendable, CustomTestStringConvertible {
    /// The event type, with an empty state key.
    let type: String
    /// The event's content.
    let content: String

    /// The changes tuwunel was seen to tear, and a name.
    static let all = [
        OtherStateChange(type: "m.room.power_levels", content: #"{"users":{"@alice:example.org":100,"@guest:example.org":50}}"#),
        OtherStateChange(type: "m.room.canonical_alias", content: ##"{"alias":"#renamed:example.org"}"##),
        OtherStateChange(type: "m.room.name", content: #"{"name":"Renamed"}"#),
    ]

    /// The type.
    var testDescription: String { type }
}

/// The natural keys (`refresh:<room>`) of the `sync.refreshRoomState` intents.
private enum LaggingRefreshQuery: StoreQuery {
    /// Every refresh, oldest first.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One key.
    typealias Row = LaggingRefreshKey

    /// The SQL.
    var sql: StaticString { "SELECT idempotency_key FROM intent WHERE kind = 'sync.refreshRoomState' ORDER BY created_commit, rowid" }
    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// One refresh intent's room.
private struct LaggingRefreshKey: SQLRowDecodable, Sendable {
    /// The text after the kind's natural-key prefix `refresh:`.
    let room: String

    /// Decodes the idempotency key bytes.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let natural = String(decoding: try row.blob(0).drop { $0 != 0 }.dropFirst(), as: UTF8.self)
        room = natural.hasPrefix("refresh:") ? String(natural.dropFirst("refresh:".count)) : natural
    }
}
