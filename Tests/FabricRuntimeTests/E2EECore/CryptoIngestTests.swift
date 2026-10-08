import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// `CryptoIngest`'s membership step and channel-repair limits (EI 1.14, 1.15, S5, S10).
@Suite(.scratchDirectory)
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

    /// An account in no encrypted room still follows its own list: the first batch tracks it and asks for one
    /// query, `device_lists.changed` naming it (a new own device, PN-S49) keeps it pending, a `left` entry
    /// naming it does not untrack it, and a re-applied batch creates no second query loop.
    @Test func ownListIsFollowedWithoutAnyEncryptedRoom() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make()
        let ingest = unit.ingest
        let alice = unit.own.user
        let lists = try DeviceListChanges(
            json: try JSONDocument.parse(Array(#"{"changed": ["@alice:fabric.test"], "left": ["@alice:fabric.test"]}"#.utf8)).root)
        let counts = try OneTimeKeyCounts(json: try JSONDocument.parse(Array(#"{"signed_curve25519": 50}"#.utf8)).root)
        let metadata = KeyMetadata(deviceLists: .known(lists), oneTimeKeyCounts: .known(counts), unusedFallbackKeyTypes: .known(["signed_curve25519"]))
        let context = IngestContext(
            continuity: .incremental(since: try SyncToken("s1")), nextBatch: try SyncToken("s2"), issuedAtCommit: try CommitSeq(0),
            serverTime: .known(ServerInstant(milliseconds: 1_760_000_000_000)), toDeviceCount: 0)

        // Act
        try await unit.write { txn throws(StoreFailure) in
            try ingest.applyKeyMetadata(metadata, context: context, in: &txn)
            try ingest.applyKeyMetadata(metadata, context: context, in: &txn)
        }

        // Assert
        let record = try await unit.read { txn throws(StoreFailure) -> TrackedUserLookup in
            guard case .interned(let nid) = try txn.lookup(alice) else { return .confirmedAbsent }
            return try TrackedUserStore.user(nid, in: txn)
        }
        guard case .found(let tracked) = record else {
            Issue.record("the own user is not tracked")
            return
        }
        #expect(tracked.tracking == .tracked)
        #expect(tracked.listState == .neverQueried)
        let pending = try await unit.read { txn throws(StoreFailure) in try TrackedUserStore.pendingQueries(limit: 10, in: txn) }
        #expect(pending.map(\.user) == [alice])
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

    /// A repair the engine ends failed, here because the server rejects its key claim, leaves its intent's
    /// name in the peer's row, yet does not block the peer: a trigger 30 minutes later is rate limited and one
    /// 61 minutes later starts a new repair (C37).
    @Test(.timeLimit(.minutes(1)))
    func failedRepairDoesNotBlockTheNextAfterAnHour() async throws {
        // Arrange
        let unit = try await CoreUnitStore.make(sender: ForbiddingServer())
        let repair = ChannelRepair(creator: unit.creator)
        let tracker = DeviceTracker(creator: unit.creator)
        let bob = try UserId("@bob:fabric.test")
        let phone = try DeviceId("PHONE")
        let identity = try DeviceIdentity.generate(for: OwnDevice(user: bob, device: phone, account: try AccountKey("00000000000000000000000000000000")))
        let listing = DeviceKeysQueryResult(
            failedServers: [], devices: [bob: [phone: Decoded<DeviceKeysObject>.decode(from: try JSONDocument.parse(identity.deviceKeys).root)]],
            masterKeys: [:], selfSigningKeys: [:], userSigningKeys: [:])
        try await unit.write { txn throws(StoreFailure) in _ = try tracker.track([bob], in: &txn) }
        let issued = try await unit.read { txn throws(StoreFailure) in try TrackedUserStore.pendingQueries(limit: 10, in: txn) }
        let peer = try await unit.write { txn throws(StoreFailure) -> Curve25519PublicKey? in
            _ = try DeviceQueryApplication.apply(listing, to: issued, validation: .never, in: &txn)
            guard case .interned(let nid) = try txn.lookup(bob) else { return nil }
            return try DeviceStore.devices(of: nid, in: txn).first?.curve25519
        }
        let curve = try #require(peer)
        let start = ServerInstant(milliseconds: 1_760_000_000_000)
        let first = try await unit.write { txn throws(StoreFailure) in try repair.trigger(peer: curve, user: bob, at: .known(start), in: &txn) }
        guard case .scheduled(let firstID) = first else {
            Issue.record("the first repair did not start: \(first)")
            return
        }

        // Act
        let outcome = try await unit.runEngine(until: firstID)
        let decisions = try await unit.write { txn throws(StoreFailure) in
            let soon = try repair.trigger(peer: curve, user: bob, at: .known(start.advanced(by: .seconds(1_800))), in: &txn)
            let later = try repair.trigger(peer: curve, user: bob, at: .known(start.advanced(by: .seconds(3_660))), in: &txn)
            return [soon, later]
        }

        // Assert
        #expect(outcome == .failed(.rejected(try ErrorCode("M_FORBIDDEN"))))
        #expect(decisions.first == .rateLimited)
        guard case .scheduled(let laterID) = decisions.last else {
            Issue.record("the repair after the hour did not start: \(decisions)")
            return
        }
        #expect(laterID != firstID)
        let record = try await unit.read { txn throws(StoreFailure) in try ChannelRepair.lastRepair(of: curve, in: txn) }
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
