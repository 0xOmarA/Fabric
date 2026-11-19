import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricWork
import Testing

/// The fourth sharing choice, every device (`SharingPolicy.allDevices`, EI 1.18), and the catch-up of refused devices,
/// with vodozemac reading the keys Fabric sends. Bob publishes a cross-signing identity and his phone, which he never
/// signed, has an Olm session, so only the choice decides whether the phone gets the room key.
@Suite(.scratchDirectory)
struct EveryDeviceSharingTests {
    /// The room every case sends in.
    static let room = try! RoomId("!every:example.org")
    /// The recipient.
    static let bob = try! UserId("@bob:example.org")
    /// Bob's phone, which he never signed.
    static let phone = try! DeviceId("BOBPHONE")

    /// With every device chosen, the unsigned phone of a person with an identity gets the session's key and no notice:
    /// the send's outcome names nobody, one `m.room_key` goes out, and vodozemac accepts it from index 0.
    @Test func withEveryDeviceAnUnsignedDeviceGetsTheKeyAndNoNotice() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let unit = try await Self.unit(policy: FixedSharingPolicy(.allDevices))

            // Act
            let preparation = try await unit.prepare(Self.room, send: IntentID.random())
            let payloads = try await unit.toDevicePayloads()

            // Assert
            guard case .ready(let session, _, let outcome) = preparation else {
                Issue.record("the preparation was not ready: \(preparation)")
                return
            }
            #expect(outcome == .allDevices)
            #expect(try await unit.shareStates(of: session) == [Self.phone.rawValue: 2])
            #expect(payloads.compactMap(\.message.plaintextTargets).isEmpty)
            let keys = payloads.compactMap(\.message.roomKey)
            #expect(keys.count == 1)
            let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(keys.first ?? "")])
            #expect(try inbound.decode(Bool.self, at: "accepted"))
            #expect(try inbound.decode(Int.self, at: "first_known_index") == 0)
        }
    }

    /// Under the production default, both an identityless member and an unsigned device of a member with an identity
    /// receive a key that an independent Megolm client uses to decrypt the outbound event.
    @Test(arguments: [false, true])
    func everyEligibleDeviceCanDecryptUnderTheDefault(publishesIdentity: Bool) async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let unit = try await EncryptionUnit.create(room: Self.room, members: [Self.bob], policy: OwnerAssembly.sharingPolicy)
            if publishesIdentity {
                try await unit.publishIdentity(of: Self.bob)
            }
            try await unit.addDeviceWithSession(Self.phone, of: Self.bob)
            try await unit.markListsFresh([Self.bob])

            // Act
            let session = try await unit.preparedSession(Self.room, send: IntentID.random())
            let payloads = try await unit.toDevicePayloads()
            let key = try #require(payloads.compactMap(\.message.roomKey).first)
            let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(key)])
            let opening = MegolmOpening(oracle: oracle, inbound: try inbound.member("inbound").int64())
            guard case .encrypted(let ciphertext) = try await unit.encrypt(try .text("read on the phone"), in: Self.room, with: session) else {
                Issue.record("the room event did not encrypt")
                return
            }

            let opened = try #require(try await opening.open(ciphertext))
            let plaintext = try JSONDocument.parse(opened.payload.encoded()).root

            // Assert
            #expect(try plaintext.member("content").decode(String.self, at: "body") == "read on the phone")
            #expect(payloads.compactMap(\.message.plaintextTargets).isEmpty)
        }
    }

    /// A list that was stale at the send may already have one device. The late device still gets the sent index.
    @Test func aDeviceMissingFromAStaleListCanReadTheFirstMessage() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let unit = try await Self.unit(policy: OwnerAssembly.sharingPolicy)
            try await unit.core.write { txn throws(StoreFailure) in
                _ = try TrackedUserStore.markDirty(Self.bob, nid: try txn.intern(Self.bob), in: &txn)
            }
            let session = try await unit.preparedSession(Self.room, send: IntentID.random())
            guard case .encrypted(let ciphertext) = try await unit.encrypt(try .text("sent while the list was stale"), in: Self.room, with: session) else {
                Issue.record("the room event did not encrypt")
                return
            }
            let before = try await unit.toDevicePayloads().compactMap(\.message.roomKey)
            let late = try DeviceId("LATE")

            // Act
            try await unit.addDeviceWithSession(late, of: Self.bob)
            try await unit.markListsFresh([Self.bob])
            _ = try await unit.prepare(Self.room, send: IntentID.random())
            let after = try await unit.toDevicePayloads().compactMap(\.message.roomKey)

            // Assert
            #expect(before.count == 1)
            try #require(after.count == 2)
            for key in after {
                let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(key)])
                let opening = MegolmOpening(oracle: oracle, inbound: try inbound.member("inbound").int64())
                #expect(try await opening.open(ciphertext)?.index == 0)
            }
        }
    }

    /// Three messages go under the default, then the account chooses every device: the next preparation shares the same
    /// session with the phone from index 0, the first message it was refused, and vodozemac reads the key from there, so
    /// the three messages become readable on the phone.
    @Test func wideningAfterThreeMessagesSharesFromTheFirstIndexRefused() async throws {
        try await Vodozemac.with { oracle in
            // Arrange
            let unit = try await Self.unit(policy: OwnerAssembly.sharingPolicy)
        try await unit.core.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn) }
            let session = try await unit.preparedSession(Self.room, send: IntentID.random())
            for text in ["one", "two", "three"] {
                _ = try await unit.encrypt(try .text(text), in: Self.room, with: session)
            }
            let refused = try await unit.shareStates(of: session)

            // Act
            try await unit.core.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.allDevices, in: &txn) }
            let preparation = try await unit.prepare(Self.room, send: IntentID.random())
            let keys = try await unit.toDevicePayloads().compactMap(\.message.roomKey)

            // Assert
            guard case .ready(let same, _, .allDevices) = preparation else {
                Issue.record("the preparation did not share with every device: \(preparation)")
                return
            }
            #expect(same == session)
            #expect(refused == [Self.phone.rawValue: 4])
            #expect(try await unit.shareStates(of: session) == [Self.phone.rawValue: 2])
            #expect(keys.count == 1)
            let inbound = try await oracle.send("inbound_group_new", ["session_key": .string(keys.first ?? "")])
            #expect(try inbound.decode(Int.self, at: "first_known_index") == 0)
        }
    }

    /// Twenty-one rooms refused the phone; the account then chooses every device. The first catch-up pass queues twenty
    /// share completions, the bound, and keeps bob's mark; the second queues the last one and clears the mark; a pass with
    /// no mark queues nothing, so a device that never qualifies is not asked about in a loop; a new mark (something that
    /// may have let the phone in) looks at every session again, twenty and then one.
    @Test func aPassQueuesAtMostTwentySessionsAndEachOnce() async throws {
        // Arrange
        let unit = try await Self.unit(policy: OwnerAssembly.sharingPolicy)
        try await unit.core.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn) }
        var rooms = [Self.room]
        for number in 1...20 {
            let room = try RoomId("!every\(number):example.org")
            unit.facts.set(room: room, encryption: .encrypted(.megolm, downgrade: .none), joined: [unit.user, Self.bob])
            rooms.append(room)
        }
        for room in rooms {
            _ = try await unit.preparedSession(room, send: IntentID.random())
        }
        var kinds = unit.core.kinds
        try kinds.register(CompleteSharesKind(context: unit.context, creator: IntentCreator(kinds: kinds)))
        let creator = IntentCreator(kinds: kinds)
        let catchUp = ShareCatchUp()
        try await unit.core.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.allDevices, in: &txn) }

        // Act
        let first = try await unit.core.write { txn throws(StoreFailure) in try catchUp.pass(creator: creator, in: &txn) }
        let markedAfterFirst = try await Self.marks(in: unit)
        let second = try await unit.core.write { txn throws(StoreFailure) in try catchUp.pass(creator: creator, in: &txn) }
        let markedAfterSecond = try await Self.marks(in: unit)
        let idle = try await unit.core.write { txn throws(StoreFailure) in try catchUp.pass(creator: creator, in: &txn) }
        let third = try await unit.core.write { txn throws(StoreFailure) in
            try ShareCatchUp.mark([try txn.intern(Self.bob)], in: &txn)
            return try catchUp.pass(creator: creator, in: &txn)
        }
        let fourth = try await unit.core.write { txn throws(StoreFailure) in try catchUp.pass(creator: creator, in: &txn) }
        let completions = try await unit.core.read { txn throws(StoreFailure) in try txn.query(CatchUpCompletions.count, NoBindings()).first ?? 0 }

        // Assert
        #expect(first == ShareCatchUp.sessionsPerPass)
        #expect(markedAfterFirst == 1)
        #expect(second == 1)
        #expect(markedAfterSecond == 0)
        #expect(idle == 0)
        #expect(third == ShareCatchUp.sessionsPerPass)
        #expect(fourth == 1)
        #expect(completions == 42)
    }

    /// The phone was refused under the default; alice then verifies bob's identity: the same transaction marks bob for
    /// the catch-up, so the next pass looks again at the sessions his devices were refused.
    @Test func verifyingAPersonMarksThemForTheCatchUp() async throws {
        // Arrange
        let unit = try await Self.unit(policy: OwnerAssembly.sharingPolicy)
        try await unit.core.write { txn throws(StoreFailure) in try SharingPolicyStore.setAccount(.crossSignedOnly, in: &txn) }
        _ = try await unit.preparedSession(Self.room, send: IntentID.random())
        let before = try await Self.marks(in: unit)

        // Act
        let update = try await unit.core.write { txn throws(StoreFailure) -> PinUpdate in
            guard case .found(let stored) = try CrossSigningKeys.key(.master, of: try txn.intern(Self.bob), in: txn),
                let master = try? Ed25519PublicKey(validating: stored.publicKey)
            else {
                return .refused
            }
            return try IdentityPins.markVerified(Self.bob, master: master, in: &txn)
        }
        let after = try await Self.marks(in: unit)

        // Assert
        #expect(before == 0)
        #expect(update == .written)
        #expect(after == 1)
    }

    /// A unit sharing under `policy` with bob joined, his identity published and his unsigned phone listed with an Olm
    /// session and a fresh list.
    private static func unit(policy: any SharingPolicySource) async throws -> EncryptionUnit {
        let unit = try await EncryptionUnit.create(room: room, members: [bob], policy: policy)
        try await unit.publishIdentity(of: bob)
        try await unit.addDeviceWithSession(phone, of: bob)
        try await unit.markListsFresh([bob])
        return unit
    }

    /// The users marked for the catch-up.
    private static func marks(in unit: EncryptionUnit) async throws -> Int64 {
        try await unit.core.read { txn throws(StoreFailure) in try txn.query(CatchUpMarkCount.count, NoBindings()).first ?? 0 }
    }
}

/// The marks of the catch-up.
private enum CatchUpMarkCount: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM share_catch_up" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The share completions queued.
private enum CatchUpCompletions: StoreQuery {
    /// The count.
    case count

    /// No parameters.
    typealias Bindings = NoBindings
    /// The count.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT count(*) FROM intent WHERE kind = 'e2ee.completeShares'" }

    /// `work`.
    var module: SchemaModuleID { WorkModule.id }
}
