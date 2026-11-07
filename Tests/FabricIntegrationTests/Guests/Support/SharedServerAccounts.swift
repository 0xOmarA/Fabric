import FabricAPI
import FabricAccount
import FabricCore
import FabricCrypto
import FabricE2EE
import FabricJSON
import FabricProtocol
import FabricRuntime
import FabricStore
import FabricSync
import FabricTestHarness
import FabricTestServer
import FabricTestStore
import FabricWork
import Foundation

/// A member signed in on a Mac of their own that shares a guest's Mac's homeserver and clock
/// (`LifecycleMac.init(sharingServerOf:)`): the server's account and the account the app created for it, in an
/// incarnation of the member's Mac that holds no runtime, as `GuestSeed` signs a guest in.
struct MemberSeed: Sendable {
    /// The member's Mac.
    let mac: LifecycleMac
    /// The member as the server registered them.
    let model: ModelAccount
    /// The member's account.
    let key: AccountKey

    /// Registers `localpart` at `other`'s server and creates the account on a new Mac sharing that server.
    static func signIn(_ localpart: String, sharingServerOf other: LifecycleMac) async throws -> MemberSeed {
        let mac = try LifecycleMac(sharingServerOf: other)
        let model = try mac.model.registerUser(localpart)
        let session = try LifecycleMac.memberSession(of: model)
        let created = try await mac.incarnation { life in
            let parts = try await life.heldApp()
            let creation = AccountCreation(stores: AppStoreCreation(environment: parts.environment), recovery: parts.environment.creationRecovery)
            return try await creation.create(for: .member(session))
        }
        let key = try created.outcome.get()
        mac.model.bind(key, to: model)
        return MemberSeed(mac: mac, model: model, key: key)
    }
}

/// One account and the launched process that owns it, as the window drives it: its commands go into the owner's inbox
/// as the window submits them, and its reads are the owner's store reads.
struct OwnedAccount: Sendable {
    /// The process that owns the account.
    let process: LifecycleProcess
    /// The account.
    let key: AccountKey
    /// The server's account of it (its user, device and first token).
    let model: ModelAccount

    /// The account's user.
    var user: UserId {
        model.userId
    }

    /// This device, as the account's components name it.
    var own: OwnDevice {
        OwnDevice(user: model.userId, device: model.deviceId, account: key)
    }

    /// Submits `payload` on `lane` into the account's inbox as the window does and tells the owner.
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane) async throws {
        try await RemovalRound.submit(payload, lane: lane, as: key, in: process)
    }

    /// Loosens the account's key sharing to `crossSignedOrIdentityless` as the Security pane does (EI 1.18): its room
    /// keys then also reach every device of a user with no cross-signing identity, such as a guest's, which the account
    /// default (`crossSignedOnly`, owner decision 15) answers with `m.unverified` instead.
    func shareWithIdentitylessUsers() async throws {
        try await submit(SharingPolicyCommand(.account(.crossSignedOrIdentityless)), lane: .independent)
    }

    /// Joins `room` as the window's Join does.
    func join(_ room: RoomId) async throws {
        try await submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
    }

    /// Sends the text `body` into `room` as the composer does.
    func send(_ body: String, in room: RoomId) async throws {
        let payload = SendRoomEventCommand(
            room: room, transaction: .generate(), eventType: try EventType("m.room.message"),
            content: JSONObject(members: [JSONObject.Member(key: "msgtype", value: "m.text"), JSONObject.Member(key: "body", value: .string(body))]))
        try await submit(payload, lane: payload.queue)
    }

    /// `body` over a snapshot of the account's store.
    func read<Value: Sendable>(_ body: @Sendable (borrowing ReadTransaction) throws(StoreFailure) -> Value) async throws -> Value {
        try await process.owner(of: key).readers.read(body).value
    }

    /// The body the account's store holds for `event`'s decryption; nil while it holds none.
    func decryptedBody(of event: EventId) async throws -> String? {
        try await read { snapshot throws(StoreFailure) in try EngineProbes.decryptedBody(event, snapshot) }
    }

    /// How the account's store holds `user`'s master key (`identity_pin.state`); nil while it holds no pin of them.
    func pin(of user: UserId) async throws -> PinState? {
        try await read { snapshot throws(StoreFailure) -> PinState? in
            guard case .interned(let nid) = try snapshot.lookup(user), case .found(let pin) = try IdentityPins.pin(of: nid, in: snapshot) else {
                return nil
            }
            return pin.state
        }
    }

    /// The account's direct chat with `other` among its rooms of `presence`, as the verification transport looks it up.
    func directChat(with other: UserId, presence: DirectRoomPresence) async throws -> RoomId? {
        let own = user
        let lookup = try await read { snapshot throws(StoreFailure) in
            try DirectRooms.existing(with: other, account: own, presence: presence, in: snapshot)
        }
        guard case .existing(let room) = lookup else {
            return nil
        }
        return room
    }

    /// The requests the server received that present the account's first token (a guest's, which an in-place upgrade
    /// keeps), from exchange `start` on, in arrival order.
    func requests(on server: MemoryHomeserver, from start: Int = 0) -> [ServerRequest] {
        server.exchanges.dropFirst(start).map(\.request).filter { $0.caller == .bearer(model.accessToken) }
    }
}

/// Settles every process of a scenario, one after another: each returns once the shared clock's activity is quiet and
/// its own accounts are decided (`LifecycleProcess.settle()`), so after the last nothing moves without a new stimulus.
func settle(_ processes: [LifecycleProcess]) async throws {
    for process in processes {
        try await process.settle()
    }
}

/// The guest-token requests a guest sent, held against the spec's own guest list (`GuestAccessOracle`, read from the
/// spec checkout, never from Fabric's table; ES 1.4.7, EI 1.36).
enum GuestTokenRequests {
    /// The spec's guest list, read once per process.
    static let oracle: Result<GuestAccessOracle, GuestAccessOracleError> = {
        do throws(GuestAccessOracleError) {
            return .success(try GuestAccessOracle(specRoot: HarnessEnvironment.current.specDirectory.deletingLastPathComponent()))
        } catch {
            return .failure(error)
        }
    }()

    /// Each of `requests` the list does not give a guest of a server advertising `advertising`, as `METHOD path`.
    static func unlisted(_ requests: [ServerRequest], advertising: SpecVersion) throws -> [String] {
        let oracle = try oracle.get()
        return requests.filter { !oracle.allows($0.method, $0.path, query: $0.query, advertising: advertising) }.map { "\($0.method.rawValue) \($0.path)" }
    }

    /// The paths of `requests` that upload signatures or cross-signing keys.
    static func signingUploads(in requests: [ServerRequest]) -> [String] {
        requests.filter { $0.path.hasSuffix("/keys/signatures/upload") || $0.path.hasSuffix("/keys/device_signing/upload") }.map(\.path)
    }

    /// The paths of `requests` that send an event into `room`.
    static func sends(in requests: [ServerRequest], into room: RoomId) -> [String] {
        let segment = room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room.rawValue
        return requests.filter { $0.method == .put && $0.path.contains("/rooms/\(segment)/send/") }.map(\.path)
    }
}

/// How one SAS flow ended, initiator first.
struct SasEnd: Sendable, Equatable {
    /// The initiator's and the responder's transports.
    let transports: [FlowTransport]
    /// The three numbers each side showed while comparing, absent where none were shown.
    let decimals: [[Int]?]
    /// Whether each side's flow ended verified.
    let verified: [Bool]
    /// The methods the responder offered, as the initiator's flow read them off its `ready`.
    let responderMethods: [VerificationMethod]
    /// The methods the initiator offered, as the responder's flow read them off the request.
    let initiatorMethods: [VerificationMethod]
}

/// One SAS flow between two accounts on processes sharing a server and clock, driven to its end through both sides'
/// production verification commands (`e2ee.verification`), every step read once every process settled: a to-device
/// message is one the server hands to the other device's parked `/sync`, an in-room one an encrypted send, so each
/// step's outcome is stored once the processes are quiet.
struct SasRun: Sendable {
    /// Every process of the scenario.
    let processes: [LifecycleProcess]

    /// `initiator` starts a flow with `target`, `responder` accepts, the initiator starts SAS, both confirm the numbers.
    func verify(_ initiator: OwnedAccount, with responder: OwnedAccount, target: VerificationTarget) async throws -> SasEnd {
        let started = try await flows(of: initiator).map(\.id)
        let answered = try await flows(of: responder).map(\.id)
        try await act(VerificationCommand.start(target), as: initiator)
        let initiatorFlow = try await newFlow(of: initiator, excluding: started)
        let responderFlow = try await newFlow(of: responder, excluding: answered)
        let requested = try await flow(responderFlow, of: responder)
        try await act(VerificationCommand.act(responderFlow, .accept), as: responder)
        let ready = try await flow(initiatorFlow, of: initiator) { if case .ready = $0.phase { true } else { false } }
        try await act(VerificationCommand.act(initiatorFlow, .startSas), as: initiator)
        let comparing = [
            try await flow(initiatorFlow, of: initiator) { Self.decimals(of: $0) != nil },
            try await flow(responderFlow, of: responder) { Self.decimals(of: $0) != nil },
        ]
        try await act(VerificationCommand.act(initiatorFlow, .confirmSas), as: initiator)
        try await act(VerificationCommand.act(responderFlow, .confirmSas), as: responder)
        let ends = [try await flow(initiatorFlow, of: initiator, until: Self.isDone), try await flow(responderFlow, of: responder, until: Self.isDone)]
        let responderMethods: [VerificationMethod] = if case .ready(let info) = ready.phase { info.theirMethods } else { [] }
        let initiatorMethods: [VerificationMethod] = if case .requested(let info) = requested.phase { info.theirMethods } else { [] }
        return SasEnd(
            transports: ends.map(\.transport), decimals: comparing.map(Self.decimals), verified: ends.map(Self.isVerified),
            responderMethods: responderMethods, initiatorMethods: initiatorMethods)
    }

    /// Submits `payload` on the independent lane as `account`'s window does and settles every process.
    private func act<Payload: CommandPayload>(_ payload: Payload, as account: OwnedAccount) async throws {
        try await account.submit(payload, lane: .independent)
        try await settle(processes)
    }

    /// Every flow `account`'s store holds.
    private func flows(of account: OwnedAccount) async throws -> [FlowSummary] {
        let reader = VerificationFlowReader(device: account.own)
        return try await account.read { snapshot throws(StoreFailure) in try reader.flows(in: snapshot) }
    }

    /// The one flow of `account` not in `excluding`.
    private func newFlow(of account: OwnedAccount, excluding: [FlowID]) async throws -> FlowID {
        guard let found = try await flows(of: account).first(where: { !excluding.contains($0.id) }) else {
            throw SasRunError.noNewFlow
        }
        return found.id
    }

    /// Flow `id` of `account` as its store holds it; `reached` must hold for it.
    private func flow(_ id: FlowID, of account: OwnedAccount, until reached: @Sendable (FlowSummary) -> Bool = { _ in true }) async throws
        -> FlowSummary
    {
        guard let found = try await flows(of: account).first(where: { $0.id == id }) else {
            throw SasRunError.flowGone
        }
        guard reached(found) else {
            throw SasRunError.notReached(found.phase)
        }
        return found
    }

    /// The three numbers a comparing flow shows.
    static func decimals(of flow: FlowSummary) -> [Int]? {
        guard case .sasComparing(let display) = flow.phase, let decimals = display.codes.decimals else {
            return nil
        }
        return [decimals.first, decimals.second, decimals.third]
    }

    /// Whether a flow ended, verified or not.
    static func isDone(_ flow: FlowSummary) -> Bool {
        if case .done = flow.phase {
            return true
        }
        return false
    }

    /// Whether a flow ended verified.
    static func isVerified(_ flow: FlowSummary) -> Bool {
        if case .done(.verified) = flow.phase {
            return true
        }
        return false
    }
}

/// Why a SAS step could not go on.
enum SasRunError: Error, Equatable {
    /// No new flow came.
    case noNewFlow
    /// The flow is no longer stored.
    case flowGone
    /// The flow stood at this phase once the processes settled, short of the one the step needs.
    case notReached(VerificationPhase)
}
