import FabricCore
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// An invite shares the room's encrypted history first (EI 1.30, D7; spec "Sharing room keys for past messages", the
/// W8.3 repair A53): the send pipeline's membership handler creates the `e2ee.shareHistory` intent in the import
/// transaction, and the invite depends on it with `mustAttemptFirst`, so a failed bundle never blocks the invite.
@Suite(.scratchDirectory)
struct InviteHistoryShareTests {
    /// The invitee.
    static let carol = try! UserId("@carol:example.org")
    /// A member the cases kick and ban.
    static let bob = try! UserId("@bob:example.org")

    /// In an encrypted room whose history is shared, an invite creates exactly one history share for the invitee and
    /// depends on it with `mustAttemptFirst`; a kick, a ban and a join in the same room create none.
    @Test func inviteIntentDependsOnTheShareMustAttemptFirst() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = try RoomId("!shared:example.org")
        try await harness.join(room, state: try Self.state(of: room, visibility: "shared", encrypted: true))

        // Act
        let invite = try await harness.submit(MembershipCommand(room: room, action: .invite(Self.carol)), lane: .serial(.room(room)))
        let shares = try await Self.shares(in: harness)
        let dependencies = try await Self.dependencies(of: invite, in: harness)
        _ = try await harness.submit(MembershipCommand(room: room, action: .kick(Self.bob)), lane: .serial(.room(room)))
        _ = try await harness.submit(MembershipCommand(room: room, action: .ban(Self.bob)), lane: .serial(.room(room)))
        _ = try await harness.submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
        let sharesAfter = try await Self.shares(in: harness)

        // Assert
        #expect(shares.map(\.invitee) == [Self.carol])
        #expect(shares.map(\.room) == [room])
        #expect(dependencies == shares.map { InviteDependency(target: $0.id, kind: 2) })
        #expect(sharesAfter.map(\.id) == shares.map(\.id))
    }

    /// No share is created for an invite to an unencrypted room, to an encrypted room whose history visibility keeps
    /// history from new members (`joined`), or by a guest's pipeline (D15); each invite carries no dependency.
    @Test func invitesThatCannotShareHistoryCreateNoShare() async throws {
        // Arrange
        let member = try await SendHarness.make()
        let guest = try await SendHarness.make(profile: .guest)
        let plain = try RoomId("!plain:example.org")
        let joined = try RoomId("!joined:example.org")
        let guarded = try RoomId("!guarded:example.org")
        try await member.join(plain, state: try Self.state(of: plain, visibility: "shared", encrypted: false))
        try await member.join(joined, state: try Self.state(of: joined, visibility: "joined", encrypted: true))
        try await guest.join(guarded, state: try Self.state(of: guarded, visibility: "shared", encrypted: true))

        // Act
        let invites = [
            try await member.submit(MembershipCommand(room: plain, action: .invite(Self.carol)), lane: .serial(.room(plain))),
            try await member.submit(MembershipCommand(room: joined, action: .invite(Self.carol)), lane: .serial(.room(joined))),
        ]
        let guestInvite = try await guest.submit(MembershipCommand(room: guarded, action: .invite(Self.carol)), lane: .serial(.room(guarded)))

        // Assert
        #expect(try await Self.shares(in: member).isEmpty)
        #expect(try await Self.shares(in: guest).isEmpty)
        for invite in invites {
            #expect(try await Self.dependencies(of: invite, in: member).isEmpty)
        }
        #expect(try await Self.dependencies(of: guestInvite, in: guest).isEmpty)
        #expect(try await Self.intentCount(of: "sync.membership", in: member) == 2)
        #expect(try await Self.intentCount(of: "sync.membership", in: guest) == 1)
    }

    /// An invite while the room waits for its state refresh (DC 6.10): the stream delivered a change of the history
    /// visibility from `joined` to `shared` in the timeline with a `state_after` that lacks it, so the visibility reads
    /// unknown and the invite creates a share. The share's `prepare` does not end the share as not shared: it hands the
    /// wait to a copy of itself that depends on the refresh with `mustAttemptFirst`. Once the refreshed state, which shows
    /// `shared`, lands, the copy's `prepare` goes on to build the bundle.
    @Test func anInviteWhileTheRoomWaitsForItsStateRefreshSharesOnTheRefreshedVisibility() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let room = try RoomId("!refreshing:example.org")
        try await harness.join(room, state: try Self.state(of: room, visibility: "joined", encrypted: true))
        let changed = try RoomEvents.state(
            "m.room.history_visibility", "", #"{"history_visibility":"shared"}"#, id: "$visibility-changed", sender: UnreadFixture.alice.rawValue, in: room)
        let refresh = try await Self.lag(room, timeline: changed, in: harness)
        _ = try await harness.submit(MembershipCommand(room: room, action: .invite(Self.carol)), lane: .serial(.room(room)))
        let created = try await Self.shares(in: harness)
        let payload = ShareHistoryPayload(room: room, invitee: Self.carol, stage: .planned)

        // Act
        let waited = try await harness.write { txn throws(StoreFailure) in Self.outcome(try harness.history.runLocal(.prepare, payload, in: &txn)) }
        let copies = try await Self.shares(in: harness).filter { !created.map(\.id).contains($0.id) }
        var dependencies: [[InviteDependency]] = []
        for copy in copies {
            dependencies.append(try await Self.dependencies(of: copy.id, in: harness))
        }
        let refreshed = try Self.state(of: room, visibility: "shared", encrypted: true).filter { $0.eventIdText != "$visibility-\(room.rawValue)" } + [changed]
        try await Self.land(refreshed, room: room, in: harness)
        let decided = try await harness.write { txn throws(StoreFailure) in Self.outcome(try harness.history.runLocal(.prepare, payload, in: &txn)) }

        // Assert
        #expect(created.map(\.invitee) == [Self.carol])
        #expect(waited == "succeeded")
        #expect(copies.map(\.invitee) == [Self.carol])
        #expect(dependencies == [[InviteDependency(target: refresh, kind: 2)]])
        #expect(decided == "next build")
    }

    /// Applies the stream's delta of `room` whose timeline carries `event` and whose `state_after` lacks it, and queues the
    /// state refresh the delta asks for, as the sync engine does; returns the refresh.
    private static func lag(_ room: RoomId, timeline event: Decoded<TimelineEvent>, in harness: SendHarness) async throws -> IntentID {
        var kinds = IntentKindRegistry()
        try kinds.register(
            RefreshRoomStateKind(
                steps: StateSnapshotSteps(
                    sender: harness.server, account: harness.schema.store.account, readers: harness.readers, paths: harness.schema.store.paths,
                    ingest: RoomStateIngest(account: SendHarness.me))))
        let creator = IntentCreator(kinds: kinds)
        let delta = RoomDelta(
            room: room, section: .join, state: .after(StateBlock(events: []), scope: .delta),
            timeline: TimelineBatch(events: [event], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        return try await harness.write { txn throws(StoreFailure) -> IntentID in
            let outcome = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomStateIngest(account: SendHarness.me).apply(delta, from: .stream(.incremental(.unobserved)), in: &txn)
            }
            guard case .needed = outcome.refresh else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "the delta asked for no refresh"))
            }
            return try RefreshRoomStateKind.enqueue(room, creator: creator, trace: TraceID.random(), in: &txn)
        }
    }

    /// Applies `state` as the complete snapshot of `room` a refresh fetched now.
    private static func land(_ state: [Decoded<TimelineEvent>], room: RoomId, in harness: SendHarness) async throws {
        let delta = RoomDelta(
            room: room, section: .join,
            state: .after(StateBlock(events: state), scope: .complete(types: StateTypeSelection(types: .all, members: .complete))),
            timeline: TimelineBatch(events: [], limited: .notLimited, prevBatch: nil, requestedLimit: try TimelineLimit(20)), receipts: [],
            accountData: [], hints: .none)
        let issuedAt = try await harness.readers.read { _ throws(StoreFailure) in () }.version.commitSeq
        try await harness.write { txn throws(StoreFailure) in
            _ = try txn.isolated(.room(room)) { txn throws(StoreFailure) in
                try RoomStateIngest(account: SendHarness.me).apply(delta, from: .fetchedSnapshot(issuedAt: issuedAt), in: &txn)
            }
        }
    }

    /// A step result in the terms the test compares: `succeeded`, or `next` with its step.
    private static func outcome(_ result: StepResult<ShareHistoryStep, ShareHistoryPayload>) -> String {
        switch result {
        case .next(let step, _): "next \(step.rawValue)"
        case .succeeded: "succeeded"
        default: "\(result)"
        }
    }

    /// The complete state of a room the account and alice joined, its history visibility `visibility`, with
    /// `m.room.encryption` when `encrypted`.
    private static func state(of room: RoomId, visibility: String, encrypted: Bool) throws -> [Decoded<TimelineEvent>] {
        var events = [
            try RoomEvents.state("m.room.create", "", #"{"room_version":"11"}"#, id: "$create-\(room.rawValue)", in: room),
            try RoomEvents.state(
                "m.room.member", UnreadFixture.alice.rawValue, #"{"membership":"join"}"#, id: "$alice-\(room.rawValue)", in: room),
            try RoomEvents.state(
                "m.room.power_levels", "", #"{"users":{"@alice:example.org":100,"@me:example.org":100}}"#, id: "$power-\(room.rawValue)", in: room),
            try RoomEvents.state(
                "m.room.history_visibility", "", #"{"history_visibility":"\#(visibility)"}"#, id: "$visibility-\(room.rawValue)", in: room),
            try RoomEvents.state("m.room.member", UnreadFixture.me.rawValue, #"{"membership":"join"}"#, id: "$me-\(room.rawValue)", in: room),
        ]
        if encrypted {
            events.append(
                try RoomEvents.state("m.room.encryption", "", #"{"algorithm":"m.megolm.v1.aes-sha2"}"#, id: "$encryption-\(room.rawValue)", in: room))
        }
        return events
    }

    /// Every `e2ee.shareHistory` intent with its payload, in creation order.
    private static func shares(in harness: SendHarness) async throws -> [CreatedShare] {
        try await harness.read { txn throws(StoreFailure) in
            var shares: [CreatedShare] = []
            for id in try txn.query(InviteIntentQuery.ofKind, ShareHistoryKind.id.rawValue) {
                guard let intent = try? IntentID(bytes: id), case .found(let payload) = try IntentRecords.payload(of: intent, as: ShareHistoryKind.self, in: txn)
                else {
                    continue
                }
                shares.append(CreatedShare(id: intent, room: payload.room, invitee: payload.invitee))
            }
            return shares
        }
    }

    /// The dependencies of `intent`.
    private static func dependencies(of intent: IntentID, in harness: SendHarness) async throws -> [InviteDependency] {
        try await harness.read { txn throws(StoreFailure) in try txn.query(InviteDependencyQuery.of, intent.bytes) }
    }

    /// How many intents of `kind` exist.
    private static func intentCount(of kind: String, in harness: SendHarness) async throws -> Int {
        try await harness.read { txn throws(StoreFailure) in try txn.query(InviteIntentQuery.ofKind, kind).count }
    }
}

/// A created history share.
private struct CreatedShare: Sendable, Equatable {
    /// Its intent.
    let id: IntentID
    /// The room it shares.
    let room: RoomId
    /// The invitee.
    let invitee: UserId
}

/// One dependency row of an intent.
private struct InviteDependency: Sendable, Equatable, SQLRowDecodable {
    /// The intent waited for.
    let target: IntentID
    /// `intent_dependency.kind` (1 mustSucceedFirst, 2 mustAttemptFirst).
    let kind: Int64

    /// A dependency from its parts.
    init(target: IntentID, kind: Int64) {
        self.target = target
        self.kind = kind
    }

    /// Decodes `depends_on, kind`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        guard let target = try? IntentID(bytes: try row.blob(0)) else {
            throw row.failure(0, .outOfRange)
        }
        self.target = target
        kind = try row.int64(1)
    }
}

/// The intents of one kind, oldest first.
private enum InviteIntentQuery: StoreQuery {
    /// By kind.
    case ofKind

    /// The kind.
    typealias Bindings = String
    /// The intent ID's bytes.
    typealias Row = [UInt8]

    /// The SQL.
    var sql: StaticString { "SELECT intent_id FROM intent WHERE kind = ? ORDER BY created_commit, intent_id" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// The dependencies of one intent.
private enum InviteDependencyQuery: StoreQuery {
    /// By dependent.
    case of

    /// The dependent's ID bytes.
    typealias Bindings = [UInt8]
    /// One dependency.
    typealias Row = InviteDependency

    /// The SQL.
    var sql: StaticString { "SELECT depends_on, kind FROM intent_dependency WHERE intent_id = ? ORDER BY depends_on" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
