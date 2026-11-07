import FabricAPI
import FabricCore
import FabricJSON
import FabricTestServer
import Testing

/// The checks of `InProcessPeer`'s SAS verification (spec "Key verification framework", "Short Authentication String
/// (SAS) verification"; docs/TESTING.md 2, "Servers"): a MAC that comes before the user's yes, starts at once,
/// cancelling, and each check of what the other device sends. Where the other side has to break the protocol, Bob's side
/// is played by hand (`HandPlayedSas`), so his peer's own checks never run and only Alice's decide the outcome.
struct InProcessPeerSasTests {
    /// Bob confirms first, and Alice's sync reads his MAC while she still shows the codes: her confirm sends her MAC and
    /// checks his at once (she has sent `done` before any further sync), and both flows end verified with each other's
    /// device key and master key.
    @Test func aMacThatComesBeforeTheUserConfirmsIsCheckedAtTheConfirmAndBothSidesEndVerified() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let aliceMaster = try await InProcessPeerTests.publishIdentity(of: world.alice)
        let bobMaster = try await InProcessPeerTests.publishIdentity(of: world.bob)
        let id = try await Self.comparing(world)
        try await world.bob.confirmSas(id)
        let receivedBefore = await world.alice.counts.verificationReceived

        // Act
        let received = try await world.alice.sync().verificationReceived &- receivedBefore
        let beforeConfirm = await world.alice.verification(id)?.phase
        try await world.alice.confirmSas(id)
        let afterConfirm = await world.alice.verification(id)?.phase
        try await world.bob.sync()
        try await world.alice.sync()

        // Assert
        let bobsKeys = PeerSasVerified(deviceKey: world.bob.signingKey, masterKey: bobMaster)
        #expect(received == 1)
        #expect(Self.isComparing(beforeConfirm))
        #expect(afterConfirm == .macChecked(bobsKeys))
        #expect(await world.alice.verification(id)?.phase == .verified(bobsKeys))
        #expect(await world.bob.verification(id)?.phase == .verified(PeerSasVerified(deviceKey: world.alice.signingKey, masterKey: aliceMaster)))
    }

    /// Both sides start SAS in a ready flow before either reads the other's start. The start of the larger user ID (the
    /// larger device ID between two devices of one user) is ignored, so only its sender sends an accept, of the other
    /// start, and both flows end verified with each other's device key.
    @Test(arguments: SasTie.allCases)
    func twoStartsAtOnceGoOnWithTheStartOfTheSmallerUserOrDeviceId(_ tie: SasTie) async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let peers = try await tie.peers(in: world)
        let id = try await peers.first.requestVerification(of: peers.second.userId, device: peers.secondAccount.deviceId, at: world.server.now)
        try await peers.second.sync()
        try await peers.second.acceptVerification(id)
        try await peers.first.sync()

        // Act
        try await peers.first.startSas(id)
        try await peers.second.startSas(id)
        try await Self.exchange(peers, rounds: 3)
        try await peers.first.confirmSas(id)
        try await peers.second.confirmSas(id)
        try await Self.exchange(peers, rounds: 2)

        // Assert
        #expect(Self.accepts(by: peers.ignoredStarter, in: world) == 1)
        #expect(Self.accepts(by: peers.keptStarter, in: world) == 0)
        #expect(await peers.first.verification(id)?.phase == .verified(PeerSasVerified(deviceKey: peers.second.signingKey, masterKey: nil)))
        #expect(await peers.second.verification(id)?.phase == .verified(PeerSasVerified(deviceKey: peers.first.signingKey, masterKey: nil)))
    }

    /// Bob confirms and his MAC is on its way when Alice's user says the codes differ: Alice's flow ends cancelled by
    /// her with `m.mismatched_sas`, Bob's ends cancelled by the other side with that code, Bob's MAC reaching Alice
    /// after the end is counted as ignored and not as handled (she handled only his ready, accept and key), and
    /// cancelling the ended flow again is refused.
    @Test func cancellingEndsTheFlowOnBothSidesAndAMessageAfterTheEndIsIgnored() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let id = try await Self.comparing(world)
        try await world.bob.confirmSas(id)

        // Act
        try await world.alice.cancelVerification(id, code: .mismatchedSas)
        try await world.bob.sync()
        try await world.alice.sync()
        let again = await InProcessPeerTests.refusal { () async throws(PeerError) in try await world.alice.cancelVerification(id, code: .user) }

        // Assert
        let ended = PeerSasCancellation(code: "m.mismatched_sas", by: .peer)
        #expect(await world.alice.verification(id)?.phase == .cancelled(ended))
        #expect(await world.bob.verification(id)?.phase == .cancelled(PeerSasCancellation(code: "m.mismatched_sas", by: .other)))
        #expect(await world.alice.counts.verificationIgnored == 1)
        #expect(await world.alice.counts.verificationReceived == 3)
        #expect(again == .verification(.outOfStep(.cancelled(ended))))
    }

    /// Alice queried Bob's keys before he had an identity (her message to the room shared its key with him), and Bob
    /// publishes one after he answered her request. Whether Alice starts (after the sync that brought his device-list
    /// change) or Bob does (his start comes in the same sync as the change), Alice queries Bob again before she fixes
    /// his keys, so her flow ends verified with his new master key instead of cancelling his MAC of it.
    @Test(arguments: [PeerSasStarter.requester, .responder])
    func keysQueriedBeforeTheOtherUserPublishedAnIdentityAreQueriedAgainSoTheFlowVerifiesHisNewMasterKey(_ starter: PeerSasStarter) async throws {
        // Arrange
        let world = try await PeerWorld.make()
        try await world.alice.send(text: "before Bob's identity", in: world.room)
        let id = try await world.alice.requestVerification(of: world.bob.userId, device: world.bobAccount.deviceId, at: world.server.now)
        try await world.bob.sync()
        try await world.bob.acceptVerification(id)
        let bobMaster = try await InProcessPeerTests.publishIdentity(of: world.bob)
        let (first, second) = starter == .requester ? (world.alice, world.bob) : (world.bob, world.alice)
        let aliceQueriesBefore = Self.keyQueries(by: world.aliceAccount, in: world)

        // Act
        if starter == .requester {
            try await world.alice.sync()
        }
        try await first.startSas(id)
        for peer in [second, first, second, first] {
            try await peer.sync()
        }
        try await world.alice.confirmSas(id)
        try await world.bob.confirmSas(id)
        for peer in [world.alice, world.bob, world.alice] {
            try await peer.sync()
        }

        // Assert
        #expect(bobMaster != nil)
        #expect(Self.keyQueries(by: world.aliceAccount, in: world) == aliceQueriesBefore &+ 1)
        #expect(await world.alice.verification(id)?.phase == .verified(PeerSasVerified(deviceKey: world.bob.signingKey, masterKey: bobMaster)))
    }

    /// Bob's hand commits in its accept to another key than the one its key message sends: Alice checks the commitment
    /// when his key arrives and cancels with `m.mismatched_commitment` instead of showing codes.
    @Test func aCommitmentThatIsNotOfTheAcceptersKeyIsCancelledAsAMismatchedCommitment() async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let hand = try await HandPlayedSas.started(in: world)

        // Act
        _ = try await hand.exchangeKeys(committing: .toAnotherKey)
        try await world.alice.sync()

        // Assert
        #expect(await world.alice.verification(hand.id)?.phase == .cancelled(PeerSasCancellation(code: "m.mismatched_commitment", by: .peer)))
        #expect(try hand.alices("cancel").field("code")?.textValue == "m.mismatched_commitment")
    }

    /// Bob's hand plays the flow honestly, his MAC (device key and master key) arriving before or after Alice's
    /// confirm: Alice checks it, sends `done`, and once Bob's `done` comes her flow ends verified with both his keys.
    /// The control of the tampered cases: the hand's commitment and MACs are right.
    @Test(arguments: MacArrival.allCases)
    func anHonestMacEndsTheFlowVerifiedWhetherItComesBeforeOrAfterTheConfirm(_ arrival: MacArrival) async throws {
        // Arrange
        let world = try await PeerWorld.make()
        let bobMaster = try await InProcessPeerTests.publishIdentity(of: world.bob)
        let hand = try await HandPlayedSas.started(in: world)
        let session = try await hand.exchangeKeys(committing: .toBobsKey)
        try await world.alice.sync()

        // Act
        try await session.deliverMac(.honest, arriving: arrival)
        let checked = await world.alice.verification(hand.id)?.phase
        try await hand.send("done", [])
        try await world.alice.sync()

        // Assert
        let bobsKeys = PeerSasVerified(deviceKey: world.bob.signingKey, masterKey: bobMaster)
        #expect(checked == .macChecked(bobsKeys))
        #expect(hand.alicesCount(of: "done") == 1)
        #expect(await world.alice.verification(hand.id)?.phase == .verified(bobsKeys))
    }

    /// Bob's hand sends a MAC whose key-list MAC leaves a key out, that lacks his device key, whose device-key MAC is of
    /// another key, or that names his device key twice, before or after Alice's confirm: Alice cancels with
    /// `m.key_mismatch` and sends no `done`.
    @Test(arguments: HandMac.tampered, MacArrival.allCases)
    func aMacWithAWrongKeyListOrKeyMacOrWithoutTheDeviceKeyIsCancelledAsAKeyMismatch(_ form: HandMac, _ arrival: MacArrival) async throws {
        // Arrange
        let world = try await PeerWorld.make()
        _ = try await InProcessPeerTests.publishIdentity(of: world.bob)
        let hand = try await HandPlayedSas.started(in: world)
        let session = try await hand.exchangeKeys(committing: .toBobsKey)
        try await world.alice.sync()

        // Act
        try await session.deliverMac(form, arriving: arrival)

        // Assert
        #expect(await world.alice.verification(hand.id)?.phase == .cancelled(PeerSasCancellation(code: "m.key_mismatch", by: .peer)))
        #expect(try hand.alices("cancel").field("code")?.textValue == "m.key_mismatch")
        #expect(hand.alicesCount(of: "done") == 0)
    }

    /// Bob's hand offers what Alice's peer does not run: a `ready` without `m.sas.v1`, an accept or a start with the
    /// deprecated MAC alone (the spec forbids it when both offer the v2 MAC), or a start of another method beside her
    /// SAS start. Alice cancels the first three with `m.unknown_method` and the last with `m.unexpected_message`.
    @Test(arguments: UnrunnableOffer.allCases)
    func anOfferThePeerDoesNotRunIsCancelledWithTheCodeTheSpecNames(_ offer: UnrunnableOffer) async throws {
        // Arrange
        let world = try await PeerWorld.make()

        // Act
        let hand = try await offer.play(in: world)

        // Assert
        #expect(await world.alice.verification(hand.id)?.phase == .cancelled(PeerSasCancellation(code: offer.code, by: .peer)))
        #expect(try hand.alices("cancel").field("code")?.textValue == offer.code)
    }

    /// Alice requests verification of Bob's device, Bob answers `ready`, Alice starts SAS and both exchange keys: both
    /// flows show their codes. Returns the flow's ID.
    static func comparing(_ world: PeerWorld) async throws -> String {
        let id = try await world.alice.requestVerification(of: world.bob.userId, device: world.bobAccount.deviceId, at: world.server.now)
        try await world.bob.sync()
        try await world.bob.acceptVerification(id)
        try await world.alice.sync()
        try await world.alice.startSas(id)
        try await world.bob.sync()
        try await world.alice.sync()
        try await world.bob.sync()
        try await world.alice.sync()
        return id
    }

    /// `rounds` times the second peer syncs and then the first.
    static func exchange(_ peers: TiedPeers, rounds: Int) async throws {
        for _ in 0..<rounds {
            try await peers.second.sync()
            try await peers.first.sync()
        }
    }

    /// How many `m.key.verification.accept` `account` sent.
    static func accepts(by account: ModelAccount, in world: PeerWorld) -> Int {
        world.server.count(
            matching: RequestPattern(
                .put, pathPrefix: "/_matrix/client/v3/sendToDevice/m.key.verification.accept/", caller: .only(.bearer(account.accessToken))))
    }

    /// How many `POST /keys/query` `account` sent.
    static func keyQueries(by account: ModelAccount, in world: PeerWorld) -> Int {
        world.server.count(matching: RequestPattern(.post, "/_matrix/client/v3/keys/query", caller: .only(.bearer(account.accessToken))))
    }

    /// Whether `phase` shows codes to compare.
    static func isComparing(_ phase: PeerSasPhase?) -> Bool {
        guard case .comparing = phase else {
            return false
        }
        return true
    }
}

/// Who verifies whom when both start at once.
enum SasTie: Sendable, CaseIterable, CustomTestStringConvertible {
    /// Alice and Bob: their user IDs decide.
    case twoUsers
    /// Two devices of Alice: their device IDs decide.
    case twoDevicesOfOneUser

    /// The peers of the case: Alice first, and Bob or Alice's second device (keys uploaded) second.
    func peers(in world: PeerWorld) async throws -> TiedPeers {
        switch self {
        case .twoUsers:
            return TiedPeers(first: world.alice, firstAccount: world.aliceAccount, second: world.bob, secondAccount: world.bobAccount)
        case .twoDevicesOfOneUser:
            let account = try world.model.addDevice(for: world.aliceAccount)
            let device = try InProcessPeer(connection: world.server, account: account)
            try await device.uploadKeys(oneTimeKeys: 5)
            return TiedPeers(first: world.alice, firstAccount: world.aliceAccount, second: device, secondAccount: account)
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}

/// Two peers that verify each other, the first the requester.
struct TiedPeers {
    /// The requester.
    let first: InProcessPeer
    /// Its account.
    let firstAccount: ModelAccount
    /// The responder.
    let second: InProcessPeer
    /// Its account.
    let secondAccount: ModelAccount

    /// The account whose start the spec ignores when both start: the larger user ID by its bytes, or between two
    /// devices of one user the larger device ID.
    var ignoredStarter: ModelAccount {
        secondIsSmaller ? firstAccount : secondAccount
    }

    /// The account whose start both go on with.
    var keptStarter: ModelAccount {
        secondIsSmaller ? secondAccount : firstAccount
    }

    /// Whether the second account's ID is the smaller one the spec compares.
    private var secondIsSmaller: Bool {
        firstAccount.userId == secondAccount.userId
            ? secondAccount.deviceId.rawValue.utf8.lexicographicallyPrecedes(firstAccount.deviceId.rawValue.utf8)
            : secondAccount.userId.rawValue.utf8.lexicographicallyPrecedes(firstAccount.userId.rawValue.utf8)
    }
}

/// An offer Bob's hand makes that Alice's peer does not run.
enum UnrunnableOffer: Sendable, CaseIterable, CustomTestStringConvertible {
    /// Bob answers Alice's request with `ready` offering QR codes only.
    case readyWithoutSas
    /// Bob accepts Alice's start with the deprecated `hkdf-hmac-sha256`.
    case acceptWithTheOldMac
    /// Bob starts in the ready flow offering only `hkdf-hmac-sha256`.
    case startWithTheOldMacAlone
    /// Bob starts `m.reciprocate.v1` while Alice's SAS start waits.
    case startOfAnotherMethodBesideAlices

    /// The `code` Alice's cancel carries.
    var code: String {
        switch self {
        case .readyWithoutSas, .acceptWithTheOldMac, .startWithTheOldMacAlone: "m.unknown_method"
        case .startOfAnotherMethodBesideAlices: "m.unexpected_message"
        }
    }

    /// Plays the offer to Alice and lets her sync read it.
    func play(in world: PeerWorld) async throws -> HandPlayedSas {
        let device = ModelMember("from_device", .string(world.bobAccount.deviceId.rawValue))
        switch self {
        case .readyWithoutSas:
            return try await HandPlayedSas.requested(in: world, offering: ["m.qr_code.scan.v1"])
        case .acceptWithTheOldMac:
            let hand = try await HandPlayedSas.started(in: world)
            try await hand.accept(committing: .toBobsKey, macMethod: "hkdf-hmac-sha256")
            try await world.alice.sync()
            return hand
        case .startWithTheOldMacAlone:
            let hand = try await HandPlayedSas.requested(in: world)
            try await hand.send(
                "start",
                [
                    device, ModelMember("method", "m.sas.v1"), ModelMember("key_agreement_protocols", ["curve25519-hkdf-sha256"]),
                    ModelMember("hashes", ["sha256"]), ModelMember("message_authentication_codes", ["hkdf-hmac-sha256"]),
                    ModelMember("short_authentication_string", ["decimal", "emoji"]),
                ])
            try await world.alice.sync()
            return hand
        case .startOfAnotherMethodBesideAlices:
            let hand = try await HandPlayedSas.started(in: world)
            try await hand.send("start", [device, ModelMember("method", "m.reciprocate.v1"), ModelMember("secret", "c2VjcmV0")])
            try await world.alice.sync()
            return hand
        }
    }

    /// The case's name in the test report.
    var testDescription: String {
        "\(self)"
    }
}
