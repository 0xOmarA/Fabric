import FabricAPI
import FabricAccount
import FabricCore
import FabricE2EE
import FabricJSON
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricTestServer
import FabricTestTime
import FabricWork

/// A member account owned by the app's production `ProcessRuntime` over a `ServerModel`, and Alice, an
/// `InProcessPeer` on the same server whose keys and cross-signing identity are published, so a test drives the peer
/// against Fabric's own flows (docs/TESTING.md 2, "Servers"). The member is created as sign-in creates it
/// (`AccountCreation` of a `SignedInSession`); every request of its owner is the runtime's own and every answer the
/// model's, on one manual clock nothing advances. `/versions`, `GET /login` and `/auth_metadata`, which the model does
/// not serve, answer as `GuestWorld`'s do.
struct PeerMemberWorld: Sendable {
    /// The process clocks, which also date the server's answers.
    let time: ManualTimeSource
    /// The server.
    let server: MemoryHomeserver
    /// Its accounts, rooms, keys and syncs.
    let model: ServerModel
    /// The member as the model registered it.
    let member: ModelAccount
    /// The member's process environment.
    let unit: RuntimeUnit
    /// The member's account.
    let key: AccountKey
    /// The runtime that owns it.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
    /// Alice's account.
    let aliceAccount: ModelAccount
    /// Alice.
    let alice: InProcessPeer

    /// The world, settled: the runtime owns the member, whose keys are up, and Alice's keys and identity are up.
    static func start() async throws -> PeerMemberWorld {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server)
        server.answerAlways(GuestWorld.loginFlows, with: .response(.ok(["flows": [["type": "m.login.password"]]])))
        server.answerAlways(GuestWorld.versions, with: .response(.ok(["versions": ["v1.1", "v1.2", "v1.19"]])))
        server.answerAlways(GuestWorld.authMetadata, with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")))
        let member = try model.registerUser("noor")
        let unit = try await RuntimeUnit.make(role: .app, time: time.timeSource, sender: server.sender(time: time.timeSource), syncJitter: .none)
        let session = SignedInSession(
            homeserver: try HomeserverURL(validating: "https://example.org"), userId: member.userId, deviceId: member.deviceId, api: .legacy,
            tokens: IssuedTokens(access: member.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)), signIn: .password)
        let creation = AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
        let key = try await creation.create(for: .member(session))
        model.bind(key, to: member)
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: key)
        let running = unit.environment.time.activity.root("test.member") { await runtime.run() }
        await recorder.waitForOwning()
        _ = await time.activity.idle()
        let aliceAccount = try model.registerUser("alice")
        let alice = try InProcessPeer(connection: server, account: aliceAccount)
        try await alice.uploadKeys()
        try await alice.publishCrossSigning()
        _ = await time.activity.idle()
        return PeerMemberWorld(
            time: time, server: server, model: model, member: member, unit: unit, key: key, runtime: runtime, running: running,
            aliceAccount: aliceAccount, alice: alice)
    }

    /// Returns once nothing in the world moves without a new stimulus (`GuestWorld.settle()`).
    func settle() async {
        _ = await time.activity.idle()
    }

    /// The member's runtime of the current lease.
    func owner() async throws -> AccountRuntime {
        guard let owner = await runtime.coordinator.runtime(of: key) else {
            throw GuestWorldError.notOwned
        }
        return owner
    }

    /// Submits `payload` on `lane` as the window does, imports it into the owner's store and returns once the world
    /// settled.
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane = .independent) async throws {
        let owner = try await owner()
        _ = try await owner.submitter.submit(try Command(payload, lane: lane, origin: .ui))
        _ = try await owner.owner.importer.importPending()
        await settle()
    }

    /// An encrypted room Alice made and the member joined through the window's Join, after Alice's sync saw the join.
    func encryptedRoom() async throws -> RoomId {
        let room = try await alice.createRoom(inviting: [member.userId], encrypted: true)
        await settle()
        try await submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
        try await alice.sync()
        return room
    }

    /// Every verification flow the member's store holds.
    func flows() async throws -> [FlowSummary] {
        let reader = VerificationFlowReader(device: OwnDevice(user: member.userId, device: member.deviceId, account: key))
        return try await owner().readers.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }.value
    }

    /// The member's one flow whose ID is not in `excluding`, once the world is idle.
    func newFlow(excluding: [FlowID]) async throws -> FlowSummary {
        guard let found = try await flows().first(where: { !excluding.contains($0.id) }) else {
            throw GuestVerificationError.noNewFlow
        }
        return found
    }

    /// Flow `id` of the member as its store holds it once the world is idle.
    func flow(_ id: FlowID) async throws -> FlowSummary {
        guard let found = try await flows().first(where: { $0.id == id }) else {
            throw GuestVerificationError.flowGone
        }
        return found
    }

    /// How the member's store holds Alice's master key (`identity_pin.state`); nil while it holds no pin of her.
    func pinOfAlice() async throws -> PinState? {
        let alice = aliceAccount.userId
        return try await owner().readers.read { snapshot throws(StoreFailure) -> PinState? in
            guard case .interned(let nid) = try snapshot.lookup(alice), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                return nil
            }
            return pin.state
        }.value
    }

    /// The decrypted `body` of `event` in the member's store; nil while it is not decrypted.
    func body(of event: EventId) async throws -> String? {
        try await owner().readers.read { snapshot throws(StoreFailure) in
            let reader = DecryptedPayloadReader()
            guard case .interned(let reference) = try snapshot.lookup(event), case .decrypted(let decrypted) = try reader.read(reference.nid, in: snapshot),
                let contents = try? decrypted.payload.contents()
            else {
                return nil
            }
            return try? contents.content.document().root.decode(String.self, at: "body")
        }.value
    }

    /// The reaction groups of `event` in the member's store.
    func reactions(on event: EventId) async throws -> [ReactionGroup] {
        try await owner().readers.read { snapshot throws(StoreFailure) in try RelationsRead.reactions(on: event, in: snapshot) }.value
    }

    /// The member's device key and master key as Alice's `/keys/query` reads them, in the form Alice's flow records the
    /// keys it verified.
    func memberKeys() async throws -> PeerSasVerified? {
        let user = member.userId.rawValue
        let body: JSONValue = ["device_keys": [JSONKey(user): []]]
        let reply = await server.exchange(
            ServerRequest(.post, "/_matrix/client/v3/keys/query", body: .bytes(body.encoded()), caller: .bearer(aliceAccount.accessToken)))
        guard case .answered(let answer) = reply else {
            return nil
        }
        let root = try JSONDocument.parse(answer.body).root.value()
        let device = root.field("device_keys")?.field(user)?.field(member.deviceId.rawValue)
        guard let deviceKey = device?.field("keys")?.field("ed25519:" + member.deviceId.rawValue)?.textValue else {
            return nil
        }
        let master = root.field("master_keys")?.field(user)?.field("keys")?.objectMembers?.first?.value.textValue
        return PeerSasVerified(deviceKey: deviceKey, masterKey: master)
    }

    /// Quits the runtime and stops the server.
    func end() async {
        await runtime.quit(.terminating)
        await running.value
        server.shutDown()
    }
}
