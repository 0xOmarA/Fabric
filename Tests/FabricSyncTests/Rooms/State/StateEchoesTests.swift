import FabricCore
import FabricJSON
import FabricProtocol
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// The echo of a state write the account made (`StateEchoes.newest`, CR-W12-100, DC 13.2) over a real store fed through
/// DC's state ingest: only an event that an incremental sync delivered and that a commit after the write's bound first
/// stored counts, and among those the latest commit's wins, then within one commit the event stored last. The bound is
/// the store's commit read before the write is recorded, as `RoomSettingsAdmin` reads it.
@Suite(.scratchDirectory)
struct StateEchoesTests {
    /// The account's own server, which the guarded ACL edits keep.
    static let ownServer = try! ServerName("example.org")
    /// The ACL with nothing denied.
    static let open = #"{"allow":["*"],"deny":[]}"#
    /// The ACL that denies `evil.example`.
    static let blocked = #"{"allow":["*"],"deny":["evil.example"]}"#
    /// An incremental sync observed without a break: its events arrive as `Arrival.liveSync`.
    static let liveSync = StateDelivery.stream(.incremental(.continuous(span: .seconds(1))))
    /// An incremental sync whose window is not bounded: its events arrive as `Arrival.catchUpSync`.
    static let catchUpSync = StateDelivery.stream(.incremental(.unobserved))
    /// A skeleton after a lost sync token: its events arrive as `Arrival.snapshot`.
    static let reSkeleton = StateDelivery.stream(.skeleton(.afterContinuityLoss))

    /// The verifier's scenario: the room's ACL with nothing denied arrived by live sync; `evil.example` was then blocked
    /// from another device while this Mac's sync token had expired, so the block reached the store in a re-skeleton;
    /// and the user unblocks `evil.example` offline (the bound is read then). The older live-sync event shows the
    /// unblock's effect, but a commit before the bound stored it, so it is no echo of the unblock: nothing is, and the
    /// unblock's follow cannot end on it while the edit is still queued.
    @Test func olderLiveSyncEventIsNoEchoOfAnEditRecordedAfterANewerSnapshotEvent() async throws {
        // Arrange
        let harness = try await Self.joinedRoom()
        try await harness.apply(try RoomEvents.join(RoomEvents.after([Self.acl(Self.open, id: "$acl-open")])), from: Self.liveSync)
        try await harness.apply(
            try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom() + [Self.acl(Self.blocked, id: "$acl-block")])), from: Self.reSkeleton)
        let bound = try await harness.commit()
        let unblock = try KeyedDocumentEdit(.serverACL(RoomEvents.room, .remove(.deny, try ACLPattern("evil.example")), ServerACLGuard(keeping: Self.ownServer)))
        let stored = try await Self.stored(["$acl-open", "$acl-block"], in: harness)

        // Act
        let echo = try await Self.echo("m.room.server_acl", syncedAfter: bound, in: harness)

        // Assert
        #expect(stored.map(\.arrival) == [Arrival.liveSync.rawValue, Arrival.snapshot.rawValue])
        #expect(SharedDocumentMerge.isEffectPresent(unblock, in: .present(try Self.object(Self.open))))
        #expect(!SharedDocumentMerge.isEffectPresent(unblock, in: .present(try Self.object(Self.blocked))))
        #expect(echo == nil)
    }

    /// An event that sync delivered in the commit the bound was read at was stored before the write was recorded, so it
    /// is no echo of the write: the bound excludes its own commit.
    @Test func eventTheBoundsOwnCommitStoredIsNoEcho() async throws {
        // Arrange
        let harness = try await Self.joinedRoom()
        try await harness.apply(try RoomEvents.join(RoomEvents.after([Self.acl(Self.open, id: "$acl-open")])), from: Self.liveSync)
        let bound = try await harness.commit()
        let stored = try await Self.stored(["$acl-open"], in: harness)

        // Act
        let echo = try await Self.echo("m.room.server_acl", syncedAfter: bound, in: harness)

        // Assert
        #expect(stored.map(\.commit) == [bound.value])
        #expect(echo == nil)
    }

    /// An event of the key that a re-skeleton stored after the bound shows the room's state, not the write's echo: only
    /// the two sync arrivals count.
    @Test func eventASkeletonStoredAfterTheBoundIsNoEcho() async throws {
        // Arrange
        let harness = try await Self.joinedRoom()
        try await harness.apply(try RoomEvents.join(RoomEvents.after([Self.acl(Self.blocked, id: "$acl-block")])), from: Self.liveSync)
        let bound = try await harness.commit()
        try await harness.apply(
            try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom() + [Self.acl(Self.open, id: "$acl-open")])), from: Self.reSkeleton)

        // Act
        let echo = try await Self.echo("m.room.server_acl", syncedAfter: bound, in: harness)

        // Assert
        #expect(echo == nil)
    }

    /// Two syncs after the bound each deliver an event of the key; the second sync's event was first seen (and given its
    /// NID) before the first sync's, as a reference to it can make it. The echo is the event the latest commit stored,
    /// whatever its NID: a later sync shows a newer state of the room.
    @Test func echoIsTheEventOfTheLatestCommitThoughItsNIDIsOlder() async throws {
        // Arrange
        let harness = try await Self.joinedRoom()
        let bound = try await harness.commit()
        try await harness.write { txn throws(StoreFailure) in
            _ = try txn.intern(try Self.eventID("$acl-second"), receivedIn: try txn.intern(RoomEvents.room))
        }
        try await harness.apply(try RoomEvents.join(RoomEvents.after([Self.acl(Self.blocked, id: "$acl-first")])), from: Self.liveSync)
        try await harness.apply(try RoomEvents.join(RoomEvents.after([Self.acl(Self.open, id: "$acl-second")])), from: Self.catchUpSync)
        let stored = try await Self.stored(["$acl-first", "$acl-second"], in: harness)

        // Act
        let echo = try await Self.echo("m.room.server_acl", syncedAfter: bound, in: harness)

        // Assert
        #expect(stored.map(\.arrival) == [Arrival.liveSync.rawValue, Arrival.catchUpSync.rawValue])
        #expect(stored.count == 2 && stored[0].commit < stored[1].commit)
        #expect(stored.count == 2 && stored[0].nid > stored[1].nid)
        #expect(echo == (try Self.object(Self.open)))
    }

    /// One sync after the bound delivers two events of the key in its timeline (a server whose `state` precedes the
    /// timeline, so the timeline's state events are replayed in order): both are stored by one commit, and the echo is
    /// the one stored last, the newer state.
    @Test func withinOneCommitTheEventStoredLastIsTheEcho() async throws {
        // Arrange
        let harness = try await Self.joinedRoom()
        let bound = try await harness.commit()
        let timeline = [try Self.acl(Self.blocked, id: "$acl-first"), try Self.acl(Self.open, id: "$acl-second")]
        try await harness.apply(try RoomEvents.join(RoomEvents.legacy([]), timeline: timeline), from: Self.liveSync)
        let stored = try await Self.stored(["$acl-first", "$acl-second"], in: harness)

        // Act
        let echo = try await Self.echo("m.room.server_acl", syncedAfter: bound, in: harness)

        // Assert
        #expect(stored.map(\.arrival) == [Arrival.liveSync.rawValue, Arrival.liveSync.rawValue])
        #expect(stored.count == 2 && stored[0].commit == stored[1].commit)
        #expect(stored.count == 2 && stored[0].nid < stored[1].nid)
        #expect(echo == (try Self.object(Self.open)))
    }

    // MARK: Support

    /// A store holding the base room, joined through the first skeleton.
    static func joinedRoom() async throws -> RoomStateHarness {
        let harness = try await RoomStateHarness.make()
        try await harness.apply(try RoomEvents.join(RoomEvents.fullSnapshot(try RoomEvents.baseRoom())), from: .stream(.skeleton(.initialLogin)))
        return harness
    }

    /// The room's `m.room.server_acl` event `id` with the JSON text `content`.
    static func acl(_ content: String, id: String) throws -> Decoded<TimelineEvent> {
        try RoomEvents.state("m.room.server_acl", "", content, id: id)
    }

    /// The JSON text `text` as an object.
    static func object(_ text: String) throws -> JSONObject {
        try JSONObject(json: try JSONDocument.parse(Array(text.utf8)).root)
    }

    /// The event ID `text`.
    static func eventID(_ text: String) throws(StoreFailure) -> EventId {
        do {
            return try EventId(text)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "bad event ID"))
        }
    }

    /// The echo of a write of `type` (state key `""`) in the harness's room whose bound is `bound`.
    static func echo(_ type: String, syncedAfter bound: CommitSeq, in harness: RoomStateHarness) async throws -> JSONObject? {
        try await harness.read { txn throws(StoreFailure) in
            try StateEchoes.newest(type, stateKey: "", of: RoomEvents.room, syncedAfter: bound, in: txn)
        }
    }

    /// How the store holds each of `events`, in the order given; an event it does not hold is left out.
    private static func stored(_ events: [String], in harness: RoomStateHarness) async throws -> [EchoCandidate] {
        try await harness.read { txn throws(StoreFailure) in
            var lines: [EchoCandidate] = []
            for event in events {
                lines += try txn.query(EchoCandidateProbe.ofEvent, event)
            }
            return lines
        }
    }
}

/// One stored event's NID, first commit and first arrival.
private struct EchoCandidate: Sendable, SQLRowDecodable {
    /// `event.event_nid`.
    let nid: Int64
    /// `event.first_commit`.
    let commit: Int64
    /// `event.first_arrival`.
    let arrival: Int64

    /// Decodes the row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        nid = try row.int64(0)
        commit = try row.int64(1)
        arrival = try row.int64(2)
    }
}

/// A stored event's NID, first commit and first arrival, by event ID.
private enum EchoCandidateProbe: StoreQuery {
    /// By event ID.
    case ofEvent

    /// The event ID.
    typealias Bindings = String
    /// One event.
    typealias Row = EchoCandidate

    /// The SQL.
    var sql: StaticString {
        "SELECT e.event_nid, e.first_commit, e.first_arrival FROM event AS e JOIN event_ref AS r ON r.event_nid = e.event_nid WHERE r.event_id = ?"
    }
    /// The sync module.
    var module: SchemaModuleID { SyncModule.id }
}
