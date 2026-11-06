import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
@testable import FabricRuntime
import FabricStore
import FabricSync
import FabricWork
import FabricTestServer
import FabricTestTime
import Foundation

/// A guest account of one process role over a `ServerModel` (EI 1.36, ES 1.4.7; docs/TESTING.md 2, "Servers"): the
/// model registers the guest, the account is created as guest sign-in creates it (`AccountCreation` of a
/// `GuestSession`), and each `launch()` runs a production `ProcessRuntime` of the role that acquires it, so every request
/// the guest's owner sends is the runtime's own and every answer the model's, on one manual clock nothing advances
/// unless a test moves it by a production bound; backoffs carry no jitter (`SyncJitter.none`), so that bound is exact.
/// `/versions`, which the model does not serve, answers the versions `advertise(_:)` set last; `GET /login` answers the
/// password flow; `/auth_metadata` answers 404 `M_UNRECOGNIZED`, as tuwunel without OAuth does.
///
/// Requests go straight to the server (`MemoryHomeserverSender`), without FabricNet's coordinator: its guest rule is
/// `GuestRuleTests`' subject, so here every operation a component asks for reaches the server, and
/// `GuestRequestJudge` holds each one against the spec's own guest list.
struct GuestWorld: Sendable {
    /// `GET /versions`.
    static let versions = RequestPattern(.get, "/_matrix/client/versions")
    /// `GET /login`, which `ServerModel` does not serve.
    static let loginFlows = RequestPattern(.get, "/_matrix/client/v3/login")
    /// `GET /auth_metadata`, which `ServerModel` does not serve.
    static let authMetadata = RequestPattern(.get, "/_matrix/client/v1/auth_metadata")
    /// The process clocks, which also date the server's answers.
    let time: ManualTimeSource
    /// The server.
    let server: MemoryHomeserver
    /// Its accounts, rooms, keys and syncs.
    let model: ServerModel
    /// The guest as the model registered it.
    let guest: ModelAccount
    /// The process environment.
    let unit: RuntimeUnit
    /// The guest's account.
    let key: AccountKey

    /// A guest of a process of `role` whose server advertises `versions` and answers an upgrade as `upgrade` says, on a
    /// Mac whose host identity and boot session `host` gives.
    static func make(
        role: RuntimeRole, versions: [String], upgrade: FabricTestServer.GuestUpgrade = .asTuwunel, host: any HostIdentitySource = FixedHost()
    ) async throws -> GuestWorld {
        let time = ManualTimeSource()
        let server = MemoryHomeserver(time: time)
        let model = ServerModel(server: server)
        model.setGuestUpgrade(upgrade)
        server.answerAlways(Self.loginFlows, with: .response(.ok(["flows": [["type": "m.login.password"]]])))
        server.answerAlways(Self.versions, with: .response(.ok(["versions": .array(versions.map { .string($0) })])))
        server.answerAlways(Self.authMetadata, with: .response(.matrixError(status: 404, errcode: "M_UNRECOGNIZED", message: "Unrecognized request")))
        let guest = try model.registerGuest()
        let unit = try await RuntimeUnit.make(role: role, time: time.timeSource, sender: server.sender(time: time.timeSource), syncJitter: .none, host: host)
        let session = GuestSession(
            homeserver: try HomeserverURL(validating: "https://example.org"), userId: guest.userId, deviceId: guest.deviceId,
            tokens: IssuedTokens(access: guest.accessToken, refresh: .notIssued, lifetime: .unstated, issuedAt: .unknown(.notReportedByServer)))
        let creation = AccountCreation(stores: AppStoreCreation(environment: unit.environment), recovery: unit.environment.creationRecovery)
        let key = try await creation.create(for: .guest(session, .serverDefault))
        model.bind(key, to: guest)
        if role == .agent {
            try await unit.writeAsOwner(of: key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        }
        return GuestWorld(time: time, server: server, model: model, guest: guest, unit: unit, key: key)
    }

    /// Sends `method` `path` with `body` to the server as `account`'s device would, outside the guest's process (another
    /// person, or the server's operator acting in a user's name), and returns once the guest's runtime settled on
    /// whatever it caused.
    @discardableResult
    func act(as account: ModelAccount, _ method: HTTPMethod, _ path: String, body: JSONValue = [:]) async -> ServerReply {
        let reply = await server.exchange(ServerRequest(method, path, body: .bytes(body.encoded()), caller: .bearer(account.accessToken)))
        await settle()
        return reply
    }

    /// Returns once nothing in the world moves without a new stimulus (`Activity.idle()`): no tracked task is busy and
    /// none is parked at an external wait. `ManualTimeSource.settle()` returns while a Keychain call is on its lane
    /// thread (an external wait: a custody mirror write before a ciphertext leaves, a sealing-key read), whose answer
    /// then lands at a moment the test does not choose; a read made then, or a clock move past the call's deadline,
    /// would depend on the lane's speed. Every request of this world is to `MemoryHomeserver`, whose waits are tracked,
    /// so idleness always comes.
    func settle() async {
        _ = await time.activity.idle()
    }

    /// Moves the clocks by `duration`, as `ManualTimeSource.advance(by:)` does, then settles (`settle()`).
    func advance(by duration: Duration) async {
        await time.advance(by: duration)
        await settle()
    }

    /// The path segment of `room`, percent-encoded as on the wire.
    static func segment(_ room: RoomId) -> String {
        room.rawValue.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? room.rawValue
    }

    /// Makes `GET /login` answer `flows` from now on.
    func answerLoginFlows(_ flows: JSONValue) {
        server.stopAnswering(Self.loginFlows)
        server.answerAlways(Self.loginFlows, with: .response(.ok(["flows": flows])))
    }

    /// Makes `/versions` answer `versions` from now on.
    func advertise(_ versions: [String]) {
        server.stopAnswering(Self.versions)
        server.answerAlways(Self.versions, with: .response(.ok(["versions": .array(versions.map { .string($0) })])))
    }

    /// Starts a process runtime that acquires the guest and returns once it owns it and the runtime settled: the
    /// acquisition and the bootstrap jobs have run, and what is left waits on the server or on the clock.
    func launch() async throws -> GuestLaunch {
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: key)
        let running = unit.environment.time.activity.root("test.process") { await runtime.run() }
        await recorder.waitForOwning()
        await settle()
        return GuestLaunch(world: self, runtime: runtime, running: running, recorder: recorder)
    }

    /// The requests of the guest's device among the server's exchanges from position `start` on, in arrival order.
    func guestRequests(from start: Int = 0) -> [ServerRequest] {
        server.exchanges.dropFirst(start).map(\.request).filter(isGuestDevice)
    }

    /// Whether `request` came from the guest's device: its account, or the token the model issued it.
    func isGuestDevice(_ request: ServerRequest) -> Bool {
        switch request.caller {
        case .account(let account): account == key
        case .bearer(let token): token == guest.accessToken
        case .anonymous: false
        }
    }
}

/// One process runtime of a `GuestWorld` that owns the guest.
struct GuestLaunch: Sendable {
    /// The world.
    let world: GuestWorld
    /// The runtime.
    let runtime: ProcessRuntime
    /// Its run.
    let running: Task<Void, Never>
    /// The guest's ownership states since the launch.
    let recorder: OwnershipRecorder

    /// The guest's runtime of the current lease.
    func owner() async throws -> AccountRuntime {
        guard let owner = await runtime.coordinator.runtime(of: world.key) else {
            throw GuestWorldError.notOwned
        }
        return owner
    }

    /// What the guest's store recorded of its server: the facts and the capabilities the production surfaces derive
    /// from them under the registry row's access (`ProcessAccess.facts(of:)`, `AccountSession`).
    func recordedFacts() async throws -> GuestFactsReading {
        let stored = try await owner().readers.read { snapshot throws(StoreFailure) in try ServerFactsRecord.read(in: snapshot) }.value
        let row = try requireRow(await world.unit.registry.accounts().first { $0.key == world.key })
        let capabilities = AccountCapabilities(access: row.access, versions: stored.values.versions, policy: AccountManagementPolicy(stored))
        return GuestFactsReading(
            versions: stored.values.versions, generation: MediaEndpointGeneration(versions: stored.values.versions, access: row.access.tokenAccess), capabilities: capabilities)
    }

    /// Submits `payload` on `lane` as the window does, imports it into the owner's store and returns once the runtime
    /// settled.
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane) async throws {
        let owner = try await owner()
        let command = try Command(payload, lane: lane, origin: .ui)
        _ = try await owner.submitter.submit(command)
        _ = try await owner.owner.importer.importPending()
        await world.settle()
    }

    /// Joins `room` as the window's Join does.
    func join(_ room: RoomId) async throws {
        try await submit(MembershipCommand(room: room, action: .join(via: [])), lane: .serial(.room(room)))
    }

    /// One upgrade attempt of the guest through the runtime with the password "chosen-pw", answering every UIA stage
    /// with `answer`; returns once the attempt ended, and, when it upgraded, the owner owns again after the access
    /// change, and the runtime settled.
    func upgrade(answering answer: UIAAnswer) async -> GuestUpgradeOutcome {
        let owned = recorder.history.filter(\.isOwning).count
        let outcome = await runtime.guestUpgrade(authenticator: NoBrowserAvailable()).attempt(
            world.key, password: Passphrase("chosen-pw"), responder: ScriptedStageAnswer(answer: answer))
        if case .upgraded = outcome {
            await recorder.waitForOwning(times: owned + 1)
        }
        await world.settle()
        return outcome
    }

    /// What the guest's store holds of its upgrade: the journal, `credentials.access` and `identity_binding.gate_basis`.
    func upgradeReading() async throws -> GuestUpgradeReading {
        try await owner().readers.read { snapshot throws(StoreFailure) in
            GuestUpgradeReading(
                journal: try GuestUpgradeRecord.read(in: snapshot), credentialsAccess: try snapshot.query(GuestStoreCode.access, NoBindings()).first,
                gateBasis: try snapshot.query(GuestStoreCode.gateBasis, NoBindings()).first)
        }.value
    }

    /// Quits the runtime and waits for its run to end.
    func quit() async {
        await runtime.quit(.terminating)
        await running.value
    }
}

/// What a guest's store holds of its upgrade.
struct GuestUpgradeReading: Sendable, Equatable {
    /// The `guest_upgrade` journal.
    let journal: GuestUpgradeLookup
    /// `credentials.access` (1 member, 2 guest).
    let credentialsAccess: Int64?
    /// `identity_binding.gate_basis` (1 the server's marker, 2 local evidence).
    let gateBasis: Int64?
}

/// The codes of a guest's credentials and identity binding.
private enum GuestStoreCode: StoreQuery {
    /// `credentials.access`.
    case access
    /// `identity_binding.gate_basis`.
    case gateBasis

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .access: "SELECT access FROM credentials WHERE id = 1"
        case .gateBasis: "SELECT gate_basis FROM identity_binding WHERE id = 1"
        }
    }
    /// `account`.
    var module: SchemaModuleID { .account }
}

/// No browser sheet can be shown; the model asks for none.
struct NoBrowserAvailable: WebAuthenticator {
    /// No window can present the sheet.
    func authenticate(_ request: WebAuthRequest) async throws(WebAuthFailure) -> WebAuthResult {
        throw .presentationUnavailable
    }
}

/// Answers every UIA stage with one scripted answer.
struct ScriptedStageAnswer: UIAResponder {
    /// The answer.
    let answer: UIAAnswer

    /// `answer`, whatever the stage.
    func respond(to request: UIAStageRequest) async -> UIAAnswer {
        answer
    }
}

/// What a guest's store recorded of its server.
struct GuestFactsReading: Sendable, Equatable {
    /// The versions.
    let versions: Knowledge<SupportedVersions>
    /// The media endpoints the guest's token uses.
    let generation: MediaEndpointGeneration
    /// The capabilities.
    let capabilities: AccountCapabilities
}

/// Holds requests a guest sent against `guest_access.md` (ES 1.4.7, EI 1.36): a request is admitted when the spec's own
/// guest list (`GuestAccessOracle`, read from the spec checkout, never from Fabric's table) lists it for the advertised
/// version, or when its operation needs no token (auth `none`, or an optional-token read), which a guest's coordinator
/// sends without the guest's token as for anyone not signed in (`GuestRuleTests`).
enum GuestRequestJudge {
    /// The spec's guest list, read once per process.
    static let oracle: Result<GuestAccessOracle, GuestWorldError> = {
        do {
            return .success(try GuestAccessOracle(specRoot: try SpecCheckout.root()))
        } catch {
            return .failure(.specUnreadable)
        }
    }()

    /// Each of `requests` neither listed for a server advertising `advertising` nor tokenless, as `METHOD path`.
    static func unlisted(_ requests: [ServerRequest], advertising: SpecVersion) throws -> [String] {
        let oracle = try oracle.get()
        return requests.filter { request in
            !oracle.allows(request.method, request.path, query: request.query, advertising: advertising) && !isTokenless(request)
        }.map { "\($0.method.rawValue) \($0.path)" }
    }

    /// Whether every spec operation `request` fills needs no token: auth `none`, or an optional-token read.
    static func isTokenless(_ request: ServerRequest) -> Bool {
        let matching = EndpointCatalog.specEndpoints.filter { endpoint in
            endpoint.method == request.method && fills(template: endpoint.base.prefix + endpoint.pathTemplate, path: request.path)
        }
        return !matching.isEmpty && matching.allSatisfy { $0.auth == .none || ($0.auth == .optionalToken && $0.effect == .read) }
    }

    /// Whether `path` fills `template`, each `{parameter}` one non-empty segment.
    private static func fills(template: String, path: String) -> Bool {
        let wanted = template.split(separator: "/", omittingEmptySubsequences: false)
        let given = path.split(separator: "/", omittingEmptySubsequences: false)
        guard wanted.count == given.count else {
            return false
        }
        return zip(wanted, given).allSatisfy { part, segment in
            part.hasPrefix("{") && part.hasSuffix("}") ? !segment.isEmpty : part == segment
        }
    }
}

/// The spec checkout under `.tools`, which is git-ignored and so lives only in the main checkout when the tests run
/// from a git worktree (`<main>/.claude/worktrees/<name>`).
enum SpecCheckout {
    /// The repository root, derived from this file's location.
    static let repositoryRoot = URL(filePath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent()

    /// `.tools/matrix-spec` of this checkout or of the main checkout.
    static func root() throws(GuestWorldError) -> URL {
        let own = repositoryRoot.appending(path: ".tools/matrix-spec", directoryHint: .isDirectory)
        let main = repositoryRoot.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".tools/matrix-spec", directoryHint: .isDirectory)
        guard let found = [own, main].first(where: { FileManager.default.fileExists(atPath: $0.path(percentEncoded: false)) }) else {
            throw .specUnreadable
        }
        return found
    }
}

/// Why a guest world could not go on.
enum GuestWorldError: Error, Equatable {
    /// The runtime announced ownership but holds no runtime of the account.
    case notOwned
    /// The registry holds no row of the guest.
    case notRegistered
    /// The spec checkout's guest list could not be read.
    case specUnreadable
}

/// The registry row, or `GuestWorldError.notRegistered`.
private func requireRow(_ row: RegisteredAccount?) throws(GuestWorldError) -> RegisteredAccount {
    guard let row else {
        throw .notRegistered
    }
    return row
}
