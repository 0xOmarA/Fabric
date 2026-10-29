import FabricCore
import FabricJSON
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// Suppressed rings recorded for the timeline (PN 1.9, `notify_ring_ignored`, CR-W7-21; spec `voip_events.md`
/// "Invitees"): an incoming invite whose ring the ledger suppressed because the room is public, the push rules are
/// silent or the invite is for another member is recorded with that reason in the deciding transaction; an own call,
/// an invite that rang, a settled, expired or catch-up invite records nothing.
@Suite(.scratchDirectory)
struct IgnoredRingLedgerTests {
    /// The caller.
    static let caller = try! UserId("@caller:example.org")
    /// Another member, the invitee of a call that is not for the user.
    static let bob = try! UserId("@bob:example.org")
    /// A room.
    static let room = try! RoomId("!calls:example.org")
    /// The homeserver's time when invites arrive.
    static let start = ServerInstant(milliseconds: 1_700_000_000_000)

    /// An invite in a room whose join rule is `public` rings nowhere and is recorded as ignored for the public room.
    @Test func publicRoomInviteIsRecordedAsIgnored() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller, Self.bob])
        try await fixture.placeState(Self.room, [Self.joinRule("public")])

        // Act
        try await fixture.sync(Self.room, [CallEvents.invite("$invite", from: Self.caller, call: "c1")], origin: LedgerOrigins.live())
        let ignored = try await fixture.ignoredRings()
        let rings = try await fixture.presented()

        // Assert
        #expect(ignored == ["$invite": .publicRoom])
        #expect(rings.isEmpty)
        await fixture.release()
    }

    /// An invite the push rules leave silent (`.m.rule.call` disabled) is recorded as ignored by the rules.
    @Test func inviteSilencedByThePushRulesIsRecordedAsIgnored() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestRulesWrite.global, Self.silentCalls.encoded(), effect: .changes([.pushRules: [.account]]))
        }

        // Act
        try await fixture.sync(Self.room, [CallEvents.invite("$invite", from: Self.caller, call: "c1")], origin: LedgerOrigins.live())
        let ignored = try await fixture.ignoredRings()

        // Assert
        #expect(ignored == ["$invite": .silentByRules])
        #expect(try await fixture.presented().isEmpty)
        await fixture.release()
    }

    /// An invite naming another member as its invitee never rings for the user and is recorded as not for the user.
    @Test func inviteForAnotherMemberIsRecordedAsNotForTheUser() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller, Self.bob])

        // Act
        try await fixture.sync(Self.room, [Self.invite("$invite", call: "c1", invitee: Self.bob)], origin: LedgerOrigins.live())
        let ignored = try await fixture.ignoredRings()

        // Assert
        #expect(ignored == ["$invite": .notForMe])
        #expect(try await fixture.presented().isEmpty)
        await fixture.release()
    }

    /// An invite that rings, one for the user by name, the user's own call, a call settled in its own batch, an
    /// invite too close to its end and a catch-up invite are shown or skipped as before, and none is recorded.
    @Test func invitesWhoseRingWasNotSuppressedRecordNothing() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller])

        // Act
        try await fixture.sync(Self.room, [CallEvents.invite("$rings", from: Self.caller, call: "c1")], origin: LedgerOrigins.live())
        try await fixture.sync(Self.room, [Self.invite("$named", call: "c2", invitee: LedgerFixture.me)], origin: LedgerOrigins.live())
        try await fixture.sync(Self.room, [CallEvents.invite("$own", from: LedgerFixture.me, call: "c3")], origin: LedgerOrigins.live())
        try await fixture.sync(
            Self.room, [CallEvents.invite("$settled", from: Self.caller, call: "c4"), CallEvents.hangup("$hangup", from: Self.caller, call: "c4")],
            origin: LedgerOrigins.live())
        try await fixture.sync(Self.room, [CallEvents.invite("$expired", from: Self.caller, call: "c5", lifetime: 5_000)], origin: LedgerOrigins.live())
        try await fixture.sync(
            Self.room, [CallEvents.invite("$caughtUp", from: Self.caller, call: "c6", age: 7_200_000)], origin: LedgerOrigins.catchUp(since: "s2"))
        let ignored = try await fixture.ignoredRings()
        let categories = try await fixture.presented().compactMap { $0.request?.category }

        // Assert
        #expect(ignored.isEmpty)
        #expect(categories.filter { $0 == .ring }.count == 2)
        #expect(categories.contains(.missedCall))
        await fixture.release()
    }

    /// The prune keeps the newest suppressed rings by invite and removes the older ones.
    @Test func pruneKeepsTheNewestSuppressedRings() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        fixture.homeserver.set(Self.start)
        try await fixture.createRoom(Self.room, members: [Self.caller, Self.bob])
        for index in 1...3 {
            try await fixture.sync(Self.room, [Self.invite("$i\(index)", call: "c\(index)", invitee: Self.bob)], origin: LedgerOrigins.live())
        }

        // Act
        try await fixture.prune(NotifyPruneJob(retainedIgnoredRings: 2))
        let ignored = try await fixture.ignoredRings()

        // Assert
        #expect(ignored == ["$i2": .notForMe, "$i3": .notForMe])
        await fixture.release()
    }

    /// An invite from the caller for `invitee`.
    static func invite(_ id: String, call: String, invitee: UserId) -> TestEvent {
        var members: [JSONObject.Member] = []
        if case .object(let object) = CallEvents.inviteContent(call) {
            members = object.members
        }
        members.append(JSONObject.Member(key: "invitee", value: .string(invitee.rawValue)))
        return .event(id, from: caller, type: "m.call.invite", content: .object(JSONObject(members: members)))
    }

    /// The room's `m.room.join_rules` with `rule`.
    static func joinRule(_ rule: String) -> TestEvent {
        TestEvent(
            id: try! EventId("$join-rules"), sender: caller, type: "m.room.join_rules", stateKey: "", content: ["join_rule": .string(rule)], age: 1_000,
            unsigned: [])
    }

    /// Push rules with `.m.rule.call` disabled.
    static let silentCalls: JSONValue = [
        "global": [
            "underride": [
                [
                    "rule_id": ".m.rule.call", "default": true, "enabled": false,
                    "conditions": [["kind": "event_match", "key": "type", "pattern": "m.call.invite"]],
                    "actions": ["notify", ["set_tweak": "sound", "value": "ring"]],
                ]
            ]
        ]
    ]
}

/// The room state and suppressed rings a test writes and reads.
extension LedgerFixture {
    /// Places `events` in `room`'s timeline and makes each the room's state for its type and key, as DC's state writer
    /// leaves them.
    func placeState(_ room: RoomId, _ events: [TestEvent]) async throws {
        try await write(.commandImport(.random())) { txn throws(StoreFailure) in
            _ = try Self.syncMerge(room, events, limited: false, in: &txn)
            let roomNid = try txn.intern(room)
            for event in events {
                guard case .interned(let reference) = try txn.lookup(event.id) else {
                    continue
                }
                try txn.execute(
                    TestStateWrite.upsert, Parameters(roomNid, event.type, event.stateKey ?? "", reference.nid),
                    effect: .changes([.roomState: [.room(room)]]))
            }
        }
    }

    /// Every suppressed ring by invite ID.
    func ignoredRings() async throws -> [String: IgnoredRingReason] {
        try await read { snapshot throws(StoreFailure) in
            var rings: [String: IgnoredRingReason] = [:]
            for row in try snapshot.query(TestIgnoredRingsQuery.all, NoBindings()) {
                rings[row.invite] = row.reason
            }
            return rings
        }
    }
}

/// Writes one key of `room_state`.
enum TestStateWrite: StoreStatement {
    /// Inserts or replaces the key.
    case upsert

    /// Room, type, state key, event.
    typealias Bindings = Parameters<RoomNid, String, String, EventNid>

    /// The SQL; a valid key from a stream delta, written by the next commit.
    var sql: StaticString {
        """
        INSERT OR REPLACE INTO room_state (room_nid, type, state_key, event_nid, validity, source, written_commit)
        VALUES (?1, ?2, ?3, ?4, 1, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }
    /// `sync`.
    var module: SchemaModuleID { .sync }
}

/// One suppressed ring as a test reads it.
struct TestIgnoredRing: Sendable, SQLRowDecodable {
    /// The invite's event ID.
    let invite: String
    /// The reason.
    let reason: IgnoredRingReason

    /// Decodes `event_id, reason`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        invite = try row.text(0)
        reason = try row.code(IgnoredRingReason.self, 1)
    }
}

/// Reads every suppressed ring.
enum TestIgnoredRingsQuery: StoreQuery {
    /// With the invite's ID.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One ring.
    typealias Row = TestIgnoredRing

    /// The SQL.
    var sql: StaticString {
        "SELECT r.event_id, i.reason FROM notify_ring_ignored AS i JOIN event_ref AS r ON r.event_nid = i.invite_nid"
    }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
