import FabricAPI
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestStore
import FabricWork
import Foundation
import Testing

/// What a guest's in-place upgrade means for the people it shares rooms with (EI 1.36 steps 4 and 5, 1.23 held
/// verifications, 1.12 `heldVerificationsSigned`; DC 9.10; PLAN W12.4). The guest's Mac and the Macs of Bob and Carol,
/// Fabric members, share one `MemoryHomeserver` (`ServerModel`, which upgrades guests in place keeping the token, EI
/// T7, and serves `keys/device_signing/upload` and `keys/signatures/upload`) and one manual clock; every account is owned
/// by the production app `ProcessRuntime` of its Mac, every request goes through that Mac's production
/// `RequestCoordinator`, and every step goes through the production commands (sends, joins, verification, the upgrade).
/// That tuwunel accepts a user's first cross-signing upload is `FakeServerModelInteropTests`' fact.
@Suite(.scratchDirectory)
struct GuestUpgradeNeighboursTests {
    /// Bob shares keys with users without a cross-signing identity (his sharing policy `crossSignedOrIdentityless`;
    /// under the account default the guest's device gets `m.unverified`), and his room rotates its Megolm session after
    /// every message, so each of his messages needs a new key share. His first message's key reaches the guest's
    /// device, which decrypts it before its in-place upgrade; after the upgrade Bob's next message shares its new
    /// session's key with the upgraded device, exactly once and to that device, and the upgraded account's store
    /// decrypts both messages.
    @Test func aFabricMembersMessagesFromBeforeAndAfterAnInPlaceUpgradeDecryptForTheUpgradedDevice() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .inPlace(.kept))
        mac.advertise(UpgradeNeighbours.versions)
        mac.model.setGuestGate(.strict(try GuestTokenRequests.oracle.get(), advertising: UpgradeNeighbours.advertised))
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try await MemberSeed.signIn("bob", sharingServerOf: mac)

        // Act
        let round = try await MessagesAcrossUpgrade.run(guest: guest, bob: bob, on: mac)

        // Assert
        #expect(round.sharesBeforeUpgrade == [guest.model.deviceId.rawValue])
        #expect(round.outcome == .upgraded)
        #expect(round.decryptedBeforeUpgrade == MessagesAcrossUpgrade.before)
        #expect(round.bodies == [MessagesAcrossUpgrade.before, MessagesAcrossUpgrade.after])
        #expect(round.sharesAfterUpgrade == [guest.model.deviceId.rawValue])
        #expect(round.refused == 0)
        #expect(round.ledgerViolations == [])
    }

    /// While a guest, the account verifies Bob and Carol by SAS through the production verification commands: both pins
    /// are verified on the Mac only, and the guest uploads no signature. Carol then resets her identity on another
    /// client, so her pin becomes `verifiedThenChanged`. After the in-place upgrade the server's keys show Bob's master key
    /// signed by the upgraded user's current user-signing key (the Ed25519 signature checks over the key's canonical
    /// JSON) and Carol's master key with no signature of the user; no signature upload of the upgraded device names
    /// Carol.
    @Test func aGuestsHeldVerificationsAreSignedAfterItsInPlaceUpgradeExceptThePeerWhoResetHerIdentity() async throws {
        // Arrange
        let mac = try LifecycleMac(upgrade: .inPlace(.kept))
        mac.advertise(UpgradeNeighbours.versions)
        mac.model.setGuestGate(.strict(try GuestTokenRequests.oracle.get(), advertising: UpgradeNeighbours.advertised))
        let guest = try await GuestSeed.signIn(on: mac)
        let bob = try await MemberSeed.signIn("bob", sharingServerOf: mac)
        let carol = try await MemberSeed.signIn("carol", sharingServerOf: mac)

        // Act
        let round = try await HeldVerificationsAcrossUpgrade.run(guest: guest, bob: bob, carol: carol, on: mac)

        // Assert
        #expect(round.verified == [true, true])
        #expect(round.pinsAsGuest == [.verified, .verified])
        #expect(round.signingUploadsAsGuest == [])
        #expect(round.carolPinAfterReset == .verifiedThenChanged)
        #expect(round.outcome == .upgraded)
        #expect(round.bobSignedByUserSigningKey)
        #expect(round.carolSignaturesOfTheUser == [])
        #expect(round.signedUsersAfterUpgrade.contains(bob.model.userId.rawValue))
        #expect(!round.signedUsersAfterUpgrade.contains(carol.model.userId.rawValue))
        #expect(round.refused == 0)
        #expect(round.ledgerViolations == [])
    }
}

/// The scenario's server and the steps both tests share.
enum UpgradeNeighbours {
    /// What the server advertises.
    static let versions = ["v1.1", "v1.2", "v1.19"]
    /// The newest of them, the guest list's version.
    static let advertised = SpecVersion(major: 1, minor: 19)

    /// `owner` makes an encrypted room at the server inviting `invitees`, as another of their clients would, whose
    /// `m.room.encryption` rotates the session after `rotation` messages; `owner`'s app learns of it from its `/sync`.
    static func encryptedRoom(of owner: OwnedAccount, inviting invitees: [UserId], rotatingAfter rotation: Int, on mac: LifecycleMac) async throws
        -> RoomId
    {
        let encryption: JSONValue = ["algorithm": "m.megolm.v1.aes-sha2", "rotation_period_msgs": .number(JSONNumber(rotation))]
        let body: JSONValue = [
            "preset": "private_chat", "invite": .array(invitees.map { .string($0.rawValue) }),
            "initial_state": [["type": "m.room.encryption", "state_key": "", "content": encryption]],
        ]
        let reply = await mac.server.exchange(
            ServerRequest(.post, "/_matrix/client/v3/createRoom", body: .bytes(body.encoded()), caller: .bearer(owner.model.accessToken)))
        guard case .answered(let answer) = reply, let document = try? JSONDocument.parse(answer.body), let id = try? document.root.decode(String.self, at: "room_id")
        else {
            throw LifecycleFailure.unexpected("the room was not created: \(reply)")
        }
        return try RoomId(id)
    }

    /// The guest's in-place upgrade through its app, answering the model's registration-token stage; returns once the
    /// guest is owned again after the access change and every process settled.
    static func upgrade(_ guest: OwnedAccount, settling processes: [LifecycleProcess]) async throws -> GuestUpgradeOutcome {
        let outcome = await guest.process.upgrade.attempt(guest.key, password: LifecycleMac.password, responder: ModelTokenAnswer())
        if case .upgraded = outcome {
            try await guest.process.settle(owning: guest.key, times: 2)
        }
        try await settle(processes)
        return outcome
    }

    /// The encrypted events `user` sent into `room`, as the server holds them, in order.
    static func encryptedEvents(of user: UserId, in room: RoomId, on mac: LifecycleMac) throws -> [EventId] {
        try mac.model.timeline(of: room).filter { $0.sender == user.rawValue && $0.type == "m.room.encrypted" }.map { try EventId($0.eventId) }
    }

    /// `POST /keys/query` for `user`'s keys as `asker` sends it; the answer's JSON.
    static func keys(of user: UserId, askedBy asker: AccessToken, on mac: LifecycleMac) async throws -> JSONValue {
        let body: JSONValue = ["device_keys": .members([ModelMember(user.rawValue, [])])]
        let reply = await mac.server.exchange(ServerRequest(.post, "/_matrix/client/v3/keys/query", body: .bytes(body.encoded()), caller: .bearer(asker)))
        guard case .answered(let answer) = reply, answer.status == 200, let value = try? JSONDocument.parse(answer.body).root.value() else {
            throw LifecycleFailure.unexpected("the key query of \(user.rawValue) failed: \(reply)")
        }
        return value
    }
}

/// Bob's messages around the guest's upgrade and what the upgraded account holds of them.
struct MessagesAcrossUpgrade: Sendable {
    /// Bob's message before the upgrade.
    static let before = "while you were a guest"
    /// Bob's message after it.
    static let after = "now that you have an account"

    /// The devices of the guest's user that the key share of Bob's first message reached, one entry per share.
    let sharesBeforeUpgrade: [String]
    /// The upgrade's outcome.
    let outcome: GuestUpgradeOutcome
    /// The guest's decryption of Bob's first message before the upgrade.
    let decryptedBeforeUpgrade: String?
    /// The upgraded store's decryptions of both messages, in order.
    let bodies: [String?]
    /// The devices of the guest's user that Bob's key shares reached after the upgrade began, one entry per share.
    let sharesAfterUpgrade: [String]
    /// The guest requests the server's strict gate refused.
    let refused: Int
    /// The guest Mac's registry ledger's violations.
    let ledgerViolations: [String]

    /// Both apps own their accounts; Bob's room (rotating after every message) invites the guest, who joins; Bob sends,
    /// the guest upgrades in place, Bob sends again.
    static func run(guest seed: GuestSeed, bob bobSeed: MemberSeed, on mac: LifecycleMac) async throws -> MessagesAcrossUpgrade {
        let ran = try await mac.incarnation { life -> MessagesAcrossUpgrade in
            let guestApp = try await life.launch(.app)
            let bobApp = try await life.launch(.app, on: bobSeed.mac)
            let processes = [guestApp, bobApp]
            try await guestApp.settle(owning: seed.key)
            try await bobApp.settle(owning: bobSeed.key)
            let guest = OwnedAccount(process: guestApp, key: seed.key, model: seed.model)
            let bob = OwnedAccount(process: bobApp, key: bobSeed.key, model: bobSeed.model)
            try await bob.shareWithIdentitylessUsers()
            let room = try await UpgradeNeighbours.encryptedRoom(of: bob, inviting: [guest.user], rotatingAfter: 1, on: mac)
            try await settle(processes)
            try await guest.join(room)
            try await settle(processes)
            let beforeStart = mac.server.exchanges.count
            try await bob.send(before, in: room)
            try await settle(processes)
            let sharesBefore = Self.keyShares(to: guest.user, from: bob, since: beforeStart, on: mac)
            guard let first = try UpgradeNeighbours.encryptedEvents(of: bob.user, in: room, on: mac).first else {
                throw LifecycleFailure.unexpected("Bob's first message is not on the server")
            }
            let decryptedBefore = try await guest.decryptedBody(of: first)
            let upgradeStart = mac.server.exchanges.count
            let outcome = try await UpgradeNeighbours.upgrade(guest, settling: processes)
            try await bob.send(after, in: room)
            try await settle(processes)
            var bodies: [String?] = []
            for event in try UpgradeNeighbours.encryptedEvents(of: bob.user, in: room, on: mac) {
                bodies.append(try await guest.decryptedBody(of: event))
            }
            let shares = Self.keyShares(to: guest.user, from: bob, since: upgradeStart, on: mac)
            try await guestApp.quit()
            try await bobApp.quit()
            return MessagesAcrossUpgrade(
                sharesBeforeUpgrade: sharesBefore, outcome: outcome, decryptedBeforeUpgrade: decryptedBefore, bodies: bodies, sharesAfterUpgrade: shares,
                refused: mac.model.guestRequestsRefused, ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// The devices of `user` each encrypted to-device message of `sender` from exchange `start` on reached, one entry per
    /// device per message: the Olm-wrapped room keys Bob's sends shared.
    private static func keyShares(to user: UserId, from sender: OwnedAccount, since start: Int, on mac: LifecycleMac) -> [String] {
        mac.server.exchanges.dropFirst(start).map(\.request).filter { request in
            request.caller == .bearer(sender.model.accessToken) && request.method == .put
                && request.path.hasPrefix("/_matrix/client/v3/sendToDevice/m.room.encrypted/")
        }.flatMap { request -> [String] in
            guard case .parsed(let document) = request.body.json, let body = try? document.root.value() else {
                return []
            }
            return body.field("messages")?.field(user.rawValue)?.objectMembers?.map(\.key.rawValue) ?? []
        }
    }
}

/// The guest's verifications of Bob and Carol, Carol's reset and what the server holds after the upgrade.
struct HeldVerificationsAcrossUpgrade: Sendable {
    /// Whether both of the guest's flows (Bob's, then Carol's) ended verified on both sides.
    let verified: [Bool]
    /// The guest's pins of Bob and Carol after both flows.
    let pinsAsGuest: [PinState?]
    /// The guest's signature and cross-signing uploads before the upgrade.
    let signingUploadsAsGuest: [String]
    /// The guest's pin of Carol after her reset.
    let carolPinAfterReset: PinState?
    /// The upgrade's outcome.
    let outcome: GuestUpgradeOutcome
    /// Whether Bob's master key on the server carries a valid signature by the upgraded user's current user-signing key.
    let bobSignedByUserSigningKey: Bool
    /// The signatures of the upgraded user on Carol's master key on the server, by key ID.
    let carolSignaturesOfTheUser: [String]
    /// The users the upgraded device's signature uploads name.
    let signedUsersAfterUpgrade: Set<String>
    /// The guest requests the server's strict gate refused.
    let refused: Int
    /// The guest Mac's registry ledger's violations.
    let ledgerViolations: [String]

    /// The three apps own their accounts and share Bob's encrypted room; the guest verifies Bob, then Carol; Carol
    /// resets her identity elsewhere; the guest upgrades in place.
    static func run(guest seed: GuestSeed, bob bobSeed: MemberSeed, carol carolSeed: MemberSeed, on mac: LifecycleMac) async throws
        -> HeldVerificationsAcrossUpgrade
    {
        let ran = try await mac.incarnation { life -> HeldVerificationsAcrossUpgrade in
            let guestApp = try await life.launch(.app)
            let bobApp = try await life.launch(.app, on: bobSeed.mac)
            let carolApp = try await life.launch(.app, on: carolSeed.mac)
            let processes = [guestApp, bobApp, carolApp]
            try await guestApp.settle(owning: seed.key)
            try await bobApp.settle(owning: bobSeed.key)
            try await carolApp.settle(owning: carolSeed.key)
            let guest = OwnedAccount(process: guestApp, key: seed.key, model: seed.model)
            let bob = OwnedAccount(process: bobApp, key: bobSeed.key, model: bobSeed.model)
            let carol = OwnedAccount(process: carolApp, key: carolSeed.key, model: carolSeed.model)
            let room = try await UpgradeNeighbours.encryptedRoom(of: bob, inviting: [guest.user, carol.user], rotatingAfter: 100, on: mac)
            try await settle(processes)
            try await guest.join(room)
            try await carol.join(room)
            try await settle(processes)
            let sas = SasRun(processes: processes)
            let withBob = try await sas.verify(guest, with: bob, target: .user(bob.user))
            let withCarol = try await sas.verify(guest, with: carol, target: .user(carol.user))
            let pins = [try await guest.pin(of: bob.user), try await guest.pin(of: carol.user)]
            let asGuest = GuestTokenRequests.signingUploads(in: guest.requests(on: mac.server))
            mac.model.resetIdentity(of: carol.user, publishing: try Self.newIdentity(of: carol.user))
            try await settle(processes)
            let carolPin = try await guest.pin(of: carol.user)
            let upgradeStart = mac.server.exchanges.count
            let outcome = try await UpgradeNeighbours.upgrade(guest, settling: processes)
            let ownKeys = try await UpgradeNeighbours.keys(of: guest.user, askedBy: guest.model.accessToken, on: mac)
            let bobKeys = try await UpgradeNeighbours.keys(of: bob.user, askedBy: bob.model.accessToken, on: mac)
            let carolKeys = try await UpgradeNeighbours.keys(of: carol.user, askedBy: carol.model.accessToken, on: mac)
            let signed = Self.signedUsers(in: guest.requests(on: mac.server, from: upgradeStart))
            try await guestApp.quit()
            try await bobApp.quit()
            try await carolApp.quit()
            let userSigning = ownKeys.field("user_signing_keys")?.field(guest.user.rawValue)
            return HeldVerificationsAcrossUpgrade(
                verified: [withBob.verified == [true, true], withCarol.verified == [true, true]], pinsAsGuest: pins, signingUploadsAsGuest: asGuest,
                carolPinAfterReset: carolPin, outcome: outcome,
                bobSignedByUserSigningKey: Self.isSigned(bobKeys.field("master_keys")?.field(bob.user.rawValue), by: userSigning, of: guest.user),
                carolSignaturesOfTheUser: carolKeys.field("master_keys")?.field(carol.user.rawValue)?.field("signatures")?.field(guest.user.rawValue)?
                    .objectMembers?.map(\.key.rawValue) ?? [],
                signedUsersAfterUpgrade: signed, refused: mac.model.guestRequestsRefused, ledgerViolations: mac.ledger.violations)
        }
        return try ran.outcome.get()
    }

    /// A new cross-signing identity of `user`, as another client's reset makes it: new master, self-signing and
    /// user-signing Ed25519 keys, the last two signed by the master key over their canonical JSON.
    private static func newIdentity(of user: UserId) throws -> JSONValue {
        let master = try Ed25519PrivateKey.generate()
        let masterKey = Self.key(master.publicKey, of: user, usage: "master")
        let selfSigning = try Self.signed(Self.key(try Ed25519PrivateKey.generate().publicKey, of: user, usage: "self_signing"), by: master, of: user)
        let userSigning = try Self.signed(Self.key(try Ed25519PrivateKey.generate().publicKey, of: user, usage: "user_signing"), by: master, of: user)
        return ["master_key": masterKey, "self_signing_key": selfSigning, "user_signing_key": userSigning]
    }

    /// The cross-signing key object of `user` for `usage` holding `key`.
    private static func key(_ key: Ed25519PublicKey, of user: UserId, usage: String) -> JSONValue {
        ["user_id": .string(user.rawValue), "usage": [.string(usage)], "keys": .members([ModelMember("ed25519:\(key.base64)", .string(key.base64))])]
    }

    /// `object` with `user`'s signature by `signer` over its canonical JSON.
    private static func signed(_ object: JSONValue, by signer: Ed25519PrivateKey, of user: UserId) throws -> JSONValue {
        let signature = try signer.sign(try CanonicalJSON.encode(object))
        let signatures: JSONValue = .members([ModelMember(user.rawValue, .members([ModelMember("ed25519:\(signer.publicKey.base64)", .string(signature.base64))]))])
        return object.setting("signatures", to: signatures)
    }

    /// Whether the cross-signing key `object` carries `user`'s signature by the one Ed25519 key of `signingKey` (a
    /// user-signing key object) that verifies over `object`'s canonical JSON without `signatures` and `unsigned`.
    private static func isSigned(_ object: JSONValue?, by signingKey: JSONValue?, of user: UserId) -> Bool {
        guard let object, let keys = signingKey?.field("keys")?.objectMembers, keys.count == 1, let text = keys[0].value.textValue,
            let key = try? Ed25519PublicKey(base64: text),
            let signatureText = object.field("signatures")?.field(user.rawValue)?.field("ed25519:\(text)")?.textValue,
            let signature = try? Ed25519Signature(base64: signatureText), let covered = try? CanonicalJSON.encode(object.removing(["signatures", "unsigned"]))
        else {
            return false
        }
        return key.verifies(signature, over: covered) == .valid
    }

    /// The users the signature uploads among `requests` name.
    private static func signedUsers(in requests: [ServerRequest]) -> Set<String> {
        Set(requests.filter { $0.method == .post && $0.path == "/_matrix/client/v3/keys/signatures/upload" }.flatMap { request -> [String] in
            guard case .parsed(let document) = request.body.json, let body = try? document.root.value() else {
                return []
            }
            return body.objectMembers?.map(\.key.rawValue) ?? []
        })
    }
}
