import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestServer
import FabricTestTime
import FabricWork
import Testing

/// What a guest keeps through its upgrade in place (EI 1.36 steps 1 to 5, DC 9.10; PLAN W12.4), through the production
/// `ProcessRuntime` against a `ServerModel` that upgrades guests in place and keeps the old token, as the proxy's
/// emulation of tuwunel does (weaker oracle, ES 4.2): the guest signs in, joins Bob's encrypted room through its own
/// runtime and decrypts Bob's message, whose room key Bob, an `InProcessPeer`, shares over Olm; then the upgrade runs, the
/// owner re-composes as a member, and Bob sends again in the same Megolm session. Every request is the runtime's own and
/// every answer the model's, except `GET /login`, which the model does not serve and the test answers with the password
/// flow. Every wait is for a request's arrival or for the runtime to settle; no clock moves.
@Suite(.serialized, .scratchDirectory)
struct GuestUpgradeInPlaceRuntimeTests {
    /// In place, the token kept: the outcome is `upgraded`; the registry holds one row, for the guest's `AccountKey`, user
    /// and device, now a member's; the model shows the user full and joined to Bob's room, the guest's membership events
    /// there (Bob's invite and the join) the same before and after, and the runtime sent no join or leave after the upgrade
    /// began. No request only a member sends left the guest's device before the upgrade; after it the member owner wrote
    /// the rollback marker once and sent one cross-signing upload, a whole identity of the guest's user whose master key
    /// signs the other two (the model serves no `device_signing/upload`, so whether a server accepts it is not this
    /// test's). The store held the room as joined and Bob's message decrypted before the upgrade, still holds both after
    /// it, and decrypts his message from after it.
    @Test func anInPlaceUpgradeKeepsTheGuestsUserIdDeviceRoomsAndHistory() async throws {
        // Arrange
        let world = try await GuestUpgradeWorld.start()
        let room = try await world.joinBobsRoom()
        let guestEra = try await world.bobSends("guest era", in: room)
        let storeBefore = try await world.reading(room: room, events: [guestEra])
        let requestsBefore = world.server.exchanges.count
        let memberEventsBefore = world.guestMemberships(in: room)

        // Act
        let outcome = await world.upgrade()
        let memberEra = try await world.bobSends("member era", in: room)
        let store = try await world.reading(room: room, events: [guestEra, memberEra])
        let rows = try await world.unit.registry.accounts()
        let membershipRequests = world.membershipRequests(since: requestsBefore)
        let memberOnlyBefore = world.memberOnlyRequests(in: 0..<requestsBefore)
        let memberOnlyAfter = world.memberOnlyRequests(in: requestsBefore..<world.server.exchanges.count)
        let crossSigningUploads = world.crossSigningUploads(in: requestsBefore..<world.server.exchanges.count)
        let memberEventsAfter = world.guestMemberships(in: room)
        await world.quit()

        // Assert
        #expect(storeBefore == GuestStoreReading(ownMembership: 1, bodies: ["guest era"]))
        #expect(outcome == .upgraded)
        #expect(rows.map(\.key) == [world.key])
        #expect(rows.map(\.userId) == [world.guest.userId])
        #expect(rows.map(\.deviceId) == [world.guest.deviceId])
        #expect(rows.map(\.access) == [.member])
        #expect(world.model.current(world.guest)?.kind == .full)
        #expect(world.model.membership(of: world.guest.userId, in: room) == "join")
        #expect(memberEventsBefore.map(\.membership) == ["invite", "join"])
        #expect(memberEventsAfter == memberEventsBefore)
        #expect(membershipRequests == [])
        #expect(memberOnlyBefore == [])
        #expect(memberOnlyAfter.filter { $0.hasPrefix("PUT ") && $0.contains("/account_data/app.fabric.rollback_marker") }.count == 1)
        #expect(memberOnlyAfter.filter { $0 == "POST /_matrix/client/v3/keys/device_signing/upload" }.count == 1)
        #expect(crossSigningUploads == [true])
        #expect(store.ownMembership == 1)
        #expect(store.bodies == ["guest era", "member era"])
    }

    /// Try Again after an answer the app never saw (audit once-and-order-5, G-2): the server upgraded the guest in place,
    /// keeping its token, but the attempt stopped right after the answer (the crash point `guestUpgrade.afterAnswer`
    /// leaves the journal `requested`, exactly as a lost answer whose recovery could not decide does). Try Again first asks
    /// the server what is true (`whoami` says the account is full) and reports the upgrade, with the account a member on
    /// its own device; it never says the server cannot upgrade guests, and sends no second `/register`.
    @Test func tryAgainAfterALostAnswerReportsTheUpgradeTheServerMade() async throws {
        // Arrange
        let world = try await GuestUpgradeWorld.start()
        let stop = CrashScopeRule(name: "guestUpgrade.afterAnswer", match: .every, action: .fail)
        let interrupted = await CrashPoints.withRules([stop], world: world.unit.paths.root) { _ in await world.upgrade() }
        let fullBeforeTryAgain = world.model.current(world.guest)?.kind == .full
        let registrations = world.server.count(matching: RequestPattern(.post, "/_matrix/client/v3/register"))

        // Act
        let retried = await world.upgrade()
        let rows = try await world.unit.registry.accounts()
        let registrationsAfter = world.server.count(matching: RequestPattern(.post, "/_matrix/client/v3/register"))
        await world.quit()

        // Assert
        #expect(interrupted == .failed(.network(.localFault(.unclassifiedTransportOutcome))))
        #expect(fullBeforeTryAgain)
        #expect(retried == .upgraded)
        #expect(rows.map(\.key) == [world.key])
        #expect(rows.map(\.deviceId) == [world.guest.deviceId])
        #expect(rows.map(\.access) == [.member])
        #expect(registrationsAfter == registrations)
    }
}

/// The server, the guest's process and Bob of the upgrade scenario.
struct GuestUpgradeWorld: Sendable {
    /// `GET /login`, which `ServerModel` does not serve.
    static let loginFlows = RequestPattern(.get, "/_matrix/client/v3/login")
    /// The guest device's key upload.
    static let keysUpload = RequestPattern(.post, "/_matrix/client/v3/keys/upload")
    /// The guest's process clocks, which also date the server's answers; nothing advances them.
    let time: ManualTimeSource
    /// The server.
    let server: MemoryHomeserver
    /// Its accounts, rooms, keys and syncs.
    let model: ServerModel
    /// The guest as the model registered it.
    let guest: ModelAccount
    /// Bob.
    let bob: InProcessPeer
    /// The guest's process environment.
    let unit: RuntimeUnit
    /// The guest's account.
    let key: AccountKey
    /// The guest's process runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
    /// The guest's ownership states.
    let recorder: OwnershipRecorder

    /// Registers a guest and Bob at a model that upgrades guests in place keeping the old token, creates the guest's
    /// account as guest sign-in does, starts a process runtime that owns it, and returns once its device keys are on the
    /// server and the runtime settled.
    static func start() async throws -> GuestUpgradeWorld {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server)
        model.setGuestUpgrade(.inPlace(.kept))
        server.answerAlways(Self.loginFlows, with: .response(.ok(["flows": [["type": "m.login.password"]]])))
        let guest = try model.registerGuest()
        let bob = try InProcessPeer(connection: server, account: try model.registerUser("bob"))
        try await bob.uploadKeys()
        let unit = try await RuntimeUnit.make(time: time.timeSource, sender: server.sender(time: time.timeSource))
        let session = GuestSession(
            homeserver: try HomeserverURL(validating: "https://example.org"), userId: guest.userId, deviceId: guest.deviceId,
            tokens: IssuedTokens(access: guest.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)))
        let creation = AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
        let key = try await creation.create(for: .guest(session, .serverDefault))
        model.bind(key, to: guest)
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: key)
        let running = unit.environment.time.activity.root("test.process") { await runtime.run() }
        await recorder.waitForOwning()
        _ = await server.awaitRequest(Self.keysUpload)
        await time.settle()
        return GuestUpgradeWorld(
            time: time, server: server, model: model, guest: guest, bob: bob, unit: unit, key: key, runtime: runtime, running: running,
            recorder: recorder)
    }

    /// Bob creates an encrypted room inviting the guest; the guest's runtime joins it as the window's Join does, and Bob
    /// learns of the join.
    func joinBobsRoom() async throws -> RoomId {
        let room = try await bob.createRoom(inviting: [guest.userId], encrypted: true)
        await time.settle()
        let owner = try await self.owner()
        let command = try Command(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)), origin: .ui)
        _ = try await owner.submitter.submit(command)
        let importer = await owner.owner.importer
        _ = try await importer.importPending()
        await time.settle()
        _ = try await bob.sync()
        await time.settle()
        return room
    }

    /// Bob sends `body` in `room`, sharing his session's key with the guest's device first if he has not; returns once the
    /// guest's runtime settled.
    func bobSends(_ body: String, in room: RoomId) async throws -> EventId {
        _ = try await bob.sync()
        let event = try await bob.send(text: body, in: room)
        await time.settle()
        return event
    }

    /// The guest's upgrade through the runtime, answering the registration-token stage; returns once the owner is owning
    /// again after the access change, if it is upgraded, and the runtime settled.
    func upgrade() async -> GuestUpgradeOutcome {
        let outcome = await runtime.guestUpgrade(authenticator: NoBrowserSheet()).attempt(
            key, password: Passphrase("chosen-pw"), responder: RegistrationTokenAnswer(token: "model-registration-token"))
        if case .upgraded = outcome {
            await recorder.waitForOwning(times: 2)
        }
        await time.settle()
        return outcome
    }

    /// The account's runtime of the current lease.
    func owner() async throws -> AccountRuntime {
        guard let owner = await runtime.coordinator.runtime(of: key) else {
            throw GuestUpgradeWorldError.notOwned
        }
        return owner
    }

    /// What the guest's store holds of `room` and `events`: the own membership code and each event's decrypted body.
    func reading(room: RoomId, events: [EventId]) async throws -> GuestStoreReading {
        let owner = try await self.owner()
        return try await owner.readers.read { snapshot throws(StoreFailure) in
            let reader = DecryptedPayloadReader()
            var bodies: [String?] = []
            for event in events {
                guard case .interned(let reference) = try snapshot.lookup(event), case .decrypted(let decrypted) = try reader.read(reference.nid, in: snapshot),
                    let contents = try? decrypted.payload.contents()
                else {
                    bodies.append(nil)
                    continue
                }
                bodies.append(try? contents.content.document().root.decode(String.self, at: "body"))
            }
            return GuestStoreReading(ownMembership: try snapshot.query(OwnMembershipQuery.ofRoom, room.rawValue).first, bodies: bodies)
        }.value
    }

    /// The guest's `m.room.member` events in `room` at the model, in order: each event's ID and membership.
    func guestMemberships(in room: RoomId) -> [GuestMembershipEvent] {
        model.timeline(of: room).filter { $0.type == "m.room.member" && $0.stateKey == guest.userId.rawValue }.map { event in
            guard case .object(let content) = event.content, case .string(let membership)? = content["membership"] else {
                return GuestMembershipEvent(event: event.eventId, membership: nil)
            }
            return GuestMembershipEvent(event: event.eventId, membership: membership)
        }
    }

    /// The paths of the join, leave and membership requests the server received after its first `count` requests.
    func membershipRequests(since count: Int) -> [String] {
        server.exchanges.dropFirst(count).map(\.request.path).filter { path in
            path.contains("/join") || path.contains("/leave") || path.contains("/state/m.room.member")
        }
    }

    /// The requests of the guest's device among the server's exchanges at `positions` that only a member sends (the
    /// rollback marker's account data, the backup version, cross-signing and signature uploads), as `METHOD path`.
    func memberOnlyRequests(in positions: Range<Int>) -> [String] {
        let exchanges = server.exchanges
        return exchanges[positions.clamped(to: exchanges.indices)].map(\.request).filter { request in
            let path = request.path
            return isGuestDevice(request.caller)
                && (path.contains("app.fabric.rollback_marker") || path.hasSuffix("/room_keys/version") || path.hasSuffix("/keys/device_signing/upload")
                    || path.hasSuffix("/keys/signatures/upload"))
        }.map { "\($0.method.rawValue) \($0.path)" }
    }

    /// Whether `caller` is the guest's device: its account, or the token the upgrade kept.
    private func isGuestDevice(_ caller: ServerCaller) -> Bool {
        switch caller {
        case .account(let account): account == key
        case .bearer(let token): token == guest.accessToken
        case .anonymous: false
        }
    }

    /// Whether each `/keys/device_signing/upload` of the guest's device among the server's exchanges at `positions`
    /// publishes a whole cross-signing identity of the guest's user (`publishesIdentity`), in order.
    func crossSigningUploads(in positions: Range<Int>) -> [Bool] {
        let exchanges = server.exchanges
        return exchanges[positions.clamped(to: exchanges.indices)].map(\.request).filter { request in
            isGuestDevice(request.caller) && request.method == .post && request.path == "/_matrix/client/v3/keys/device_signing/upload"
        }.map { request in
            guard case .parsed(let document) = request.body.json, let body = try? document.root.value() else {
                return false
            }
            return Self.publishesIdentity(body, of: guest.userId)
        }
    }

    /// Whether an upload `body` publishes a cross-signing identity of `user` as the spec's "Cross-signing" section asks:
    /// a master, a self-signing and a user-signing key of that user with those usages, each one Ed25519 key under the
    /// key ID it names, and the self-signing and user-signing keys signed by the master key over their canonical JSON
    /// without `signatures` and `unsigned`. Read by member name, as a server reads it.
    static func publishesIdentity(_ body: JSONValue, of user: UserId) -> Bool {
        guard let master = publicKey(body.field("master_key"), of: user, usage: "master") else {
            return false
        }
        return [("self_signing_key", "self_signing"), ("user_signing_key", "user_signing")].allSatisfy { member, usage in
            publicKey(body.field(member), of: user, usage: usage) != nil && isSigned(body.field(member), by: master, of: user)
        }
    }

    /// The one Ed25519 public key of the cross-signing key `object` of `user` for `usage`, when it is well formed.
    private static func publicKey(_ object: JSONValue?, of user: UserId, usage: String) -> String? {
        guard let object, object.field("user_id") == .string(user.rawValue), object.field("usage") == .array([.string(usage)]),
            let keys = object.field("keys")?.objectMembers, keys.count == 1, let key = keys[0].value.textValue, keys[0].key.rawValue == "ed25519:\(key)",
            (try? Ed25519PublicKey(base64: key)) != nil
        else {
            return nil
        }
        return key
    }

    /// Whether `object` carries `user`'s signature by the master key `master` over its canonical JSON.
    private static func isSigned(_ object: JSONValue?, by master: String, of user: UserId) -> Bool {
        guard let object, let text = object.field("signatures")?.field(user.rawValue)?.field("ed25519:\(master)")?.textValue,
            let signature = try? Ed25519Signature(base64: text), let key = try? Ed25519PublicKey(base64: master),
            let covered = try? CanonicalJSON.encode(object.removing(["signatures", "unsigned"]))
        else {
            return false
        }
        return key.verifies(signature, over: covered) == .valid
    }

    /// Quits the runtime, then stops the server, so no request stays parked.
    func quit() async {
        await runtime.quit(.terminating)
        await running.value
        server.shutDown()
    }
}

/// What the guest's store holds of the room and Bob's messages.
struct GuestStoreReading: Sendable, Equatable {
    /// `room_meta.own_membership` (1 joined).
    let ownMembership: Int64?
    /// Each message's decrypted `body`, absent when it is not decrypted.
    let bodies: [String?]
}

/// One of the guest's membership events at the model.
struct GuestMembershipEvent: Sendable, Equatable {
    /// Its event ID.
    let event: String
    /// Its `membership`.
    let membership: String?
}

/// Why the scenario could not go on.
enum GuestUpgradeWorldError: Error {
    /// The runtime announced ownership but holds no runtime of the account.
    case notOwned
}

/// No browser sheet can be shown; the model asks for none.
private struct NoBrowserSheet: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}

/// Answers the registration-token stage with `token`.
private struct RegistrationTokenAnswer: UIAResponder {
    /// The model's registration token.
    let token: String

    /// The answer of `request`.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        .registrationToken(token)
    }
}

/// `room_meta.own_membership` of a room.
private enum OwnMembershipQuery: StoreQuery {
    /// By room ID.
    case ofRoom

    /// The room ID.
    typealias Bindings = String
    /// The membership code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT m.own_membership FROM room_meta AS m JOIN room_ref AS r ON r.room_nid = m.room_nid WHERE r.room_id = ?1" }

    /// `sync`.
    var module: SchemaModuleID { .sync }
}
