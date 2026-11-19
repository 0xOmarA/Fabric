import FabricAPI
import FabricAccount
import FabricCore
import FabricJSON
import FabricNet
import FabricProtocol
import FabricStore
import FabricTestDoubles
import FabricTestHarness
import FabricTestStore
import FabricTestTime
import FabricWork
import Foundation

/// tuwunel behind the fault proxy and one Fabric owner of alice's account with the account-management kinds and
/// commands registered (EI 1.34, ES 3.x): commands go through the inbox and the importer, intents through the
/// engine, and every request through the coordinator, wrapped in a `HoldingSender` that records the bodies.
///
/// One test clock (`time`) drives both coordinators, the engine, the importer and the store's commit instants, so no
/// deadline or backoff passes unless a test moves it, and the engine's run is tracked work whose idleness ends a wait.
struct AccountOperationHarness: Sendable {
    /// The server.
    let server: ScenarioServer
    /// The proxy.
    let proxy: FaultProxy
    /// The account Fabric's owner signs in as: a freshly registered alice, or the server's operator when the test
    /// needs an administrator (`AccountOperationOwner`).
    let alice: TestAccount
    /// The sender every request goes through.
    let sender: HoldingSender
    /// Alice's store.
    let store: E2EEStore
    /// The registered kinds.
    let kinds: IntentKindRegistry
    /// The operations' context.
    let context: OperationContext
    /// Submits commands as the settings UI does.
    let submitter: InboxCommandSubmitter
    /// Imports them as the owner does.
    let importer: CommandImporter
    /// The clocks of the coordinators, the engine, the importer and the store.
    let time: TestTimeSource

    /// Runs `body` against a server and an owner signed in as `owner`: a tenant of the shared server for a registered
    /// user, a server of the harness's own for the operator, whose one device every tenant of a shared server would
    /// share.
    static func with<Result: Sendable>(
        owner: AccountOperationOwner = .registeredUser, _ body: @Sendable (AccountOperationHarness) async throws -> Result
    ) async throws -> Result {
        let use: ServerUse =
            switch owner {
            case .registeredUser: .tenant
            case .serverOperator: .own(reason: "Fabric signs in as the operator, whose device every tenant would share")
            }
        let server = try await ScenarioServer.open(.standard, use: use)
        let proxy: FaultProxy
        let alice: TestAccount
        do {
            proxy = try await server.proxy(clock: .real)
            switch owner {
            case .registeredUser: alice = try await server.registerUser(prefix: "alice")
            case .serverOperator: alice = try await server.operatorAccount()
            }
        } catch {
            await server.close(retaining: .keep)
            throw error
        }
        let result: Swift.Result<Result, any Error>
        do {
            let harness = try await make(server: server, proxy: proxy, alice: alice)
            result = .success(try await body(harness))
        } catch {
            result = .failure(error)
        }
        return try await server.close(proxy, after: result)
    }

    /// Submits `payload` from the UI and imports it.
    func submit<Payload: CommandPayload>(_ payload: Payload, lane: Lane = .serial(.accountSecurity)) async throws -> IntentID {
        let receipt = try await submitter.submit(try Command(payload, lane: lane, origin: .ui))
        _ = try await importer.importPending()
        return IntentID(receipt.id)
    }

    /// Runs a fresh engine (a new owner) as tracked work of `time` until `intent` is parked or gone, then stops it as a
    /// kill would. The store is read now and again after each commit of the engine's writer, never on a clock or against
    /// a deadline (docs/TESTING.md), so the commit that parks or ends the intent is the one that ends the wait; the wait
    /// fails at once (`CommitWaitFailure.idle`) when the engine's work went idle with the intent still running.
    @discardableResult
    func run(until intent: IntentID, settles: IntentSettling) async throws -> IntentStanding {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
        let standing: Result<IntentStanding, any Error>
        do {
            _ = try await engine.runUntilQuiescent()
            standing = .success(
                try await PendingWaits.shared.awaiting("the intent \(settles)") { () async throws(CommitWaitFailure<any Error>) -> IntentStanding in
                    try await CommitWait.until(feed: store.feed, idle: time.activity) { () async throws -> IntentStanding? in
                        let now = try await self.standing(of: intent)
                        switch (settles, now) {
                        case (.parked, .parked), (.gone, .gone), (_, .failed): return now
                        case (.parked, .running), (.parked, .gone), (.gone, .running), (.gone, .parked): return nil
                        }
                    }
                })
        } catch {
            standing = .failure(error)
        }
        await engine.stop()
        return try standing.get()
    }

    /// Runs one engine until every one of `intents` is gone, failed counting as an end, and answers where each stands, in
    /// order. Intents of different lanes run side by side, so a test that waits for several runs them in one engine:
    /// stopping the engine when one lane's intent ended would stop another lane's attempt in flight, which the next engine
    /// then resends (its outcome unknown) or resumes only after a pause on the test clock, which never moves.
    @discardableResult
    func run(untilGone intents: [IntentID]) async throws -> [IntentStanding] {
        let engine = IntentEngine(
            writer: store.writer, readers: store.readers, feed: store.feed, kinds: kinds, conditions: AlwaysOnline(), time: time.timeSource,
            jitter: .none)
        let standings: Result<[IntentStanding], any Error>
        do {
            _ = try await engine.runUntilQuiescent()
            standings = .success(
                try await PendingWaits.shared.awaiting("the intents gone") { () async throws(CommitWaitFailure<any Error>) -> [IntentStanding] in
                    try await CommitWait.until(feed: store.feed, idle: time.activity) { () async throws -> [IntentStanding]? in
                        var now: [IntentStanding] = []
                        for intent in intents {
                            now.append(try await self.standing(of: intent))
                        }
                        return now.allSatisfy { $0 != .running && $0 != .parked } ? now : nil
                    }
                })
        } catch {
            standings = .failure(error)
        }
        await engine.stop()
        return try standings.get()
    }

    /// Where `intent` stands in the store.
    func standing(of intent: IntentID) async throws -> IntentStanding {
        let header = try await store.read { txn throws(StoreFailure) in try IntentRecords.header(of: intent, in: txn) }
        guard case .found(let row) = header else {
            return .gone
        }
        switch row.state {
        case .parked: return .parked
        case .failed: return .failed(String(describing: row.terminalReason))
        case .pending, .awaitingObservation, .succeeded, .cancelled: return .running
        }
    }

    /// The terminal reason a failed intent recorded, `nil` while it has none.
    func terminalReason(of intent: IntentID) async throws -> TerminalReason? {
        let header = try await store.read { txn throws(StoreFailure) in try IntentRecords.header(of: intent, in: txn) }
        guard case .found(let row) = header, case .known(let reason) = row.terminalReason else {
            return nil
        }
        return reason
    }

    /// Dismisses a failed intent as the sheet's Cancel on a failed head does (C54), so the account-security lane
    /// moves on to the next operation.
    func dismiss(_ intent: IntentID) async throws -> CancelOutcome {
        let control = IntentControl(kinds: kinds)
        return try await store.write { txn throws(StoreFailure) in try control.cancel(intent, in: &txn) }
    }

    /// The operations' context of another user signed in on tuwunel, through a coordinator of its own behind the
    /// same proxy on the harness's clocks, whose stored server facts are `facts` (by default none, so they are read from
    /// tuwunel).
    func context(of account: TestAccount, key: AccountKey, facts: any StoredServerFactsSource = UnrecordedServerFacts()) throws -> OperationContext {
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: key, homeserver: homeserver), credentials: StaticToken(token: AccessToken(account.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
        return OperationContext(sender: coordinator, account: key, user: account.userID, homeserver: homeserver, facts: facts)
    }

    /// The UIA progress of a parked intent of `Operation`.
    func progress<Operation: AccountOperation>(of intent: IntentID, as operation: Operation.Type) async throws -> InteractiveAuthProgress {
        let lookup = try await store.read { txn throws(StoreFailure) in
            try IntentRecords.payload(of: intent, as: AccountOperationKind<Operation>.self, in: txn)
        }
        guard case .found(let payload) = lookup else {
            throw OperationHarnessError.missing("no payload for \(intent)")
        }
        return payload.authentication
    }

    /// Answers the parked intent's prompt as the sheet does: computes the reply from the stored challenge and
    /// submits it as `account.provideInteractiveAuth`.
    @discardableResult
    func answer<Operation: AccountOperation>(_ intent: IntentID, as operation: Operation.Type, with answer: UIAAnswer) async throws
        -> UIAStageRequest
    {
        guard case .awaitingUser(let challenge) = try await progress(of: intent, as: operation) else {
            throw OperationHarnessError.missing("\(intent) is not waiting for the user")
        }
        let prompt = InteractiveAuthPrompt(challenge: challenge, context: context.interactiveAuth)
        guard case .reply(let reply) = prompt.reply(to: answer) else {
            throw OperationHarnessError.missing("the prompt asked again")
        }
        _ = try await submit(InteractiveAuthCommand(intent: intent, operation: Operation.kindID, reply: reply), lane: .independent)
        return prompt.request
    }

    /// A raw request to tuwunel as `account`.
    func raw(_ method: FabricTestHarness.HTTPMethod, _ path: String, body: JSONValue? = nil, as account: TestAccount) async throws -> RawJSONResponse {
        try await server.request(RawAdminRequest(method: method, path: path, body: body), as: account)
    }

    /// Builds the owner.
    private static func make(server: ScenarioServer, proxy: FaultProxy, alice: TestAccount) async throws -> AccountOperationHarness {
        let account = try AccountKey("00aa11bb22cc33dd44ee55ff66778899")
        let homeserver = try HomeserverURL(validating: proxy.url.absoluteString)
        let time = TestTimeSource()
        let coordinator = RequestCoordinator(
            configuration: CoordinatorConfiguration(
                accounts: SingleAccount(account: account, homeserver: homeserver), credentials: StaticToken(token: AccessToken(alice.accessToken)),
                transport: URLSessionTransport(appVersion: "test"), time: time.timeSource, spill: .memoryOnly))
        let sender = HoldingSender(upstream: coordinator)
        let store = try await E2EEStore.create(account: account, time: time.timeSource)
        let context = OperationContext(
            sender: sender, account: account, user: alice.userID, homeserver: homeserver, facts: UnrecordedServerFacts(),
            identity: .session(try FixedIdentityAccess(server: "https://example.org", token: "abc123_OpaqueString")))
        var kinds = IntentKindRegistry()
        try AccountManagement.register(into: &kinds, context: context)
        try kinds.register(AccountOperationKind<CrossSigningResetOperation>(context: context))
        let creator = IntentCreator(kinds: kinds)
        var handlers = CommandHandlerRegistry()
        try handlers.register(AccountOperationHandler<CrossSigningResetOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<ChangePasswordOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<ProfileEditOperation>(creator: creator))
        try handlers.register(AccountOperationHandler<AdminModerationOperation>(creator: creator))
        try handlers.register(DeviceManagementHandler(creator: creator))
        try handlers.register(ThreePidHandler(creator: creator))
        try handlers.register(
            InteractiveAuthHandler(kinds: kinds, operations: AccountManagement.interactiveOperations + [CrossSigningResetOperation.self]))
        let inbox = try await InboxWriter.open(
            store.location.paths, profile: ConnectionProfile(.app), sealing: TestSealingKey(), modules: .inbox)
        return AccountOperationHarness(
            server: server, proxy: proxy, alice: alice, sender: sender, store: store, kinds: kinds, context: context,
            submitter: InboxCommandSubmitter(inbox: inbox, account: account, role: .app, signals: CountingSignals(), localImports: ImportTrigger()),
            importer: CommandImporter(inbox: inbox, writer: store.writer, handlers: handlers, time: time.timeSource), time: time)
    }
}

/// Whom the harness's Fabric owner signs in as. Every template registers its operator first, so the server's only
/// administrator is the operator: a test of what only an administrator may do signs in as it, never as a user it
/// registers itself.
enum AccountOperationOwner: Sendable {
    /// A user the harness registers (alice), with no administrator rights.
    case registeredUser
    /// The server's operator (`ScenarioServer.operatorAccount()`), its administrator and the admin room's member.
    case serverOperator
}

/// What a harness run waits for.
enum IntentSettling: Sendable, CustomStringConvertible {
    /// The intent parks.
    case parked
    /// The intent's row is gone (it succeeded).
    case gone

    /// For messages.
    var description: String {
        switch self {
        case .parked: "parks"
        case .gone: "succeeds"
        }
    }
}

/// Where an intent stands.
enum IntentStanding: Sendable, Equatable {
    /// Pending, running or awaiting its observation.
    case running
    /// Parked for the user.
    case parked
    /// Failed for good, with its reason.
    case failed(String)
    /// No row: it succeeded and was deleted.
    case gone
}

/// The UIA part of an identity reset (EI 1.28, W8.2's journal): `POST /keys/device_signing/upload` with a new
/// master key, which tuwunel protects with user-interactive authentication once cross-signing keys exist. A
/// test-only operation: it drives the account operations' UIA machinery the way the identity operation's
/// upload step will.
struct CrossSigningResetOperation: AccountOperation {
    /// `test.crossSigningReset`.
    static let kindID = IntentKindID("test.crossSigningReset")
    /// The server asks for the password.
    static let authentication = OperationAuthentication.interactive

    /// The new master key object.
    let master: CrossSigningKeyObject

    /// A reset to `master`.
    init(master: CrossSigningKeyObject) {
        self.master = master
    }

    /// The master key object of `user` with the Ed25519 public key `key` (unpadded base64).
    static func master(of user: UserId, key: String) throws -> CrossSigningKeyObject {
        let json: JSONValue = ["user_id": .string(user.rawValue), "usage": ["master"], "keys": [JSONKey("ed25519:" + key): .string(key)]]
        return try CrossSigningKeyObject(json: try JSONDocument.parse(json.encoded()).root)
    }

    /// Uploading cross-signing keys is not account management: nothing withholds it.
    func permission(under policy: AccountManagementPolicy) -> OperationPermission {
        .permitted
    }

    /// `POST /keys/device_signing/upload`.
    func send(auth: InteractiveAuthSubmission, in context: OperationContext, trace: TraceID) async throws(NetworkFailure) {
        _ = try await context.sender.send(
            UploadCrossSigningKeys(request: UploadCrossSigningKeysRequest(masterKey: master, auth: auth.data)), scope: context.scope,
            options: context.options(trace))
    }

    /// Decodes `{"master": {...}}`.
    init(json: JSONView) throws(JSONDecodingError) {
        master = try json.decode(CrossSigningKeyObject.self, at: "master")
    }

    /// Encodes the JSON form.
    func jsonValue() -> JSONValue {
        ["master": master.jsonValue()]
    }
}

/// A harness expectation about the store that did not hold.
enum OperationHarnessError: Error {
    /// Something the harness reads was not there.
    case missing(String)
}
