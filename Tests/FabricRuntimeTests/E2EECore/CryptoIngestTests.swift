import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricStore
import FabricWork
import Testing

/// `CryptoIngest`'s membership step and channel-repair limits (EI 1.14, 1.15, S5, S10).
struct CryptoIngestTests {
    /// Members joining an encrypted or not-yet-known room are tracked and queried; members of a room known to
    /// be unencrypted are not; a re-applied part tracks nobody new (EI 1.14 "oversized rooms").
    @Test func joinsAreTrackedOnlyInRoomsThatMayBeEncrypted() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let ingest = unit.ingest
        let bob = try UserId("@bob:fabric.test")
        let carol = try UserId("@carol:fabric.test")
        let dave = try UserId("@dave:fabric.test")
        let join = { (user: UserId) in MembershipTransition(user: user, before: .absent, after: .present(.join)) }
        let encrypted = MembershipChanges(encryption: .encrypted, transitions: [join(bob)], timeline: .continuous)
        let unknown = MembershipChanges(encryption: .unknown, transitions: [join(dave)], timeline: .continuous)
        let plain = MembershipChanges(encryption: .unencrypted, transitions: [join(carol)], timeline: .continuous)
        let room = try RoomId("!room:fabric.test")

        // Act
        try await unit.write { txn throws(StoreFailure) in
            try ingest.applyMembershipChanges(encrypted, room: room, in: &txn)
            try ingest.applyMembershipChanges(unknown, room: room, in: &txn)
            try ingest.applyMembershipChanges(plain, room: room, in: &txn)
            try ingest.applyMembershipChanges(encrypted, room: room, in: &txn)
        }

        // Assert
        let pending = try await unit.read { txn throws(StoreFailure) in try TrackedUserStore.pendingQueries(limit: 10, in: txn) }
        #expect(Set(pending.map(\.user)) == [bob, dave])
        #expect(pending.allSatisfy { $0.generation.value == 0 })
        #expect(try await unit.intents(of: QueryKeysKind.id) == 1)
    }

    /// A member leaving retires the room's outbound session (S5); so does a non-join membership in a limited
    /// timeline; a join in a continuous timeline does not.
    @Test func departuresAndLimitedNonJoinsRetireTheOutboundSession() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let ingest = unit.ingest
        let bob = try UserId("@bob:fabric.test")
        let rooms = try ["!join:fabric.test", "!leave:fabric.test", "!limited:fabric.test"].map { try RoomId($0) }
        let rotation = try RotationSettings(periodMilliseconds: 604_800_000, messageLimit: 100)
        try await unit.write { txn throws(StoreFailure) in
            for room in rooms {
                let session = try lifted { () throws(MegolmError) in try Megolm.newOutbound() }
                let key = try lifted { () throws(MegolmError) in try Megolm.sessionKey(session) }
                _ = try OutboundMegolmStore.create(
                    NewOutboundSession(
                        room: try txn.intern(room), state: session, initialKey: key, createdAt: ServerInstant(milliseconds: 1),
                        rotation: rotation, sharedHistory: .notShared),
                    in: &txn)
            }
        }
        let joined = MembershipChanges(
            encryption: .encrypted, transitions: [MembershipTransition(user: bob, before: .absent, after: .present(.join))],
            timeline: .continuous)
        let left = MembershipChanges(
            encryption: .encrypted, transitions: [MembershipTransition(user: bob, before: .present(.join), after: .present(.leave))],
            timeline: .continuous)
        let knocked = MembershipChanges(
            encryption: .encrypted, transitions: [MembershipTransition(user: bob, before: .absent, after: .present(.knock))],
            timeline: .limited)

        // Act
        try await unit.write { txn throws(StoreFailure) in
            try ingest.applyMembershipChanges(joined, room: rooms[0], in: &txn)
            try ingest.applyMembershipChanges(left, room: rooms[1], in: &txn)
            try ingest.applyMembershipChanges(knocked, room: rooms[2], in: &txn)
        }

        // Assert
        let retirements = try await unit.read { txn throws(StoreFailure) in
            try rooms.map { room throws(StoreFailure) -> SessionRetirement? in
                guard case .interned(let nid) = try txn.lookup(room), case .found(let stored) = try OutboundMegolmStore.session(for: nid, in: txn)
                else { return nil }
                return stored.retirement
            }
        }
        #expect(retirements == [.active, .retiring, .retiring])
    }

    /// One repair per peer per hour of homeserver time: a second trigger while the first runs is in flight,
    /// one 30 minutes after the first ended is rate limited, one 61 minutes after the first starts another,
    /// and a batch without a homeserver time starts none.
    @Test func channelRepairStartsAtMostOncePerPeerPerHour() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let repair = ChannelRepair(creator: unit.creator)
        let peer = try Curve25519PrivateKey.generate().publicKey
        let bob = try UserId("@bob:fabric.test")
        let start = ServerInstant(milliseconds: 1_760_000_000_000)

        // Act
        let decisions = try await unit.write { txn throws(StoreFailure) in
            let first = try repair.trigger(peer: peer, user: bob, at: .known(start), in: &txn)
            let whileRunning = try repair.trigger(peer: peer, user: bob, at: .known(start.advanced(by: .seconds(60))), in: &txn)
            try txn.execute(UnitRepairEnd.all, NoBindings(), effect: .bookkeeping)
            try txn.execute(UnitRepairIntentEnd.all, NoBindings(), effect: .bookkeeping)
            let soon = try repair.trigger(peer: peer, user: bob, at: .known(start.advanced(by: .seconds(1_800))), in: &txn)
            let unknown = try repair.trigger(peer: peer, user: bob, at: .unknown(.notReportedByServer), in: &txn)
            let later = try repair.trigger(peer: peer, user: bob, at: .known(start.advanced(by: .seconds(3_660))), in: &txn)
            return [first, whileRunning, soon, unknown, later]
        }

        // Assert
        guard case .scheduled(let firstID) = decisions[0], case .scheduled(let laterID) = decisions[4] else {
            Issue.record("repairs did not start: \(decisions)")
            return
        }
        #expect(firstID != laterID)
        #expect(Array(decisions[1...3]) == [.inFlight, .rateLimited, .serverTimeUnknown])
        let record = try await unit.read { txn throws(StoreFailure) in try ChannelRepair.lastRepair(of: peer, in: txn) }
        #expect(record == .found(RepairRecord(lastRepairAt: start.advanced(by: .seconds(3_660)), inFlight: .inFlight(laterID))))
    }
}

/// Removes the repair intents, as their successful recording transactions do.
private enum UnitRepairIntentEnd: StoreStatement {
    /// Every repair intent.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent WHERE kind = 'e2ee.repairChannel'" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}

/// Ends every repair, as their intents' recording transactions do.
private enum UnitRepairEnd: StoreStatement {
    /// Every row.
    case all

    /// No parameters.
    typealias Bindings = NoBindings

    /// The SQL.
    var sql: StaticString { "UPDATE olm_repair SET intent_id = NULL" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
