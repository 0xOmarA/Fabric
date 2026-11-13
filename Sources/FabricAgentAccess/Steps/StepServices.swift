package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricMCP
package import FabricRuntime
package import FabricStore
package import FabricWork
internal import Foundation

/// What the framework needs for Fabric-side steps (agent access 4.7): the `access_step` rows, the user's verified
/// answers, the grants the allow check reads, the homeserver's clock the 24-hour expiry runs on, and the legacy URL
/// elicitations each session sent. The agent's composition backs it (W12.7e) with `agent.sqlite`, W12.7d's answer and
/// grant readers and each account's `ServerClockEstimate`; the framework tests back it with a scratch `agent.sqlite` and
/// memory doubles.
package struct StepServices: Sendable {
    /// How long a step lives (4.7).
    package static let lifetime: Duration = .seconds(24 * 60 * 60)

    /// The `access_step` rows.
    let store: any StepStore
    /// The verified answers.
    let answers: any StepAnswerReading
    /// The grants the allow check reads.
    let grants: any StepGrantReading
    /// Each account's homeserver clock.
    let serverClock: any AccessServerClock
    /// The legacy URL elicitations each session sent, by `elicitationId`.
    let elicitations: StepElicitations

    /// Services from their parts.
    package init(
        store: any StepStore, answers: any StepAnswerReading, grants: any StepGrantReading, serverClock: any AccessServerClock,
        elicitations: StepElicitations
    ) {
        self.store = store
        self.answers = answers
        self.grants = grants
        self.serverClock = serverClock
        self.elicitations = elicitations
    }
}

/// The `access_step` rows as the framework reaches them (agent access 4.3, 4.7); `agent.sqlite` is the production store.
package protocol StepStore: Sendable {
    /// Inserts `row` unless its id exists; the row now stored for the id.
    func insertStep(_ row: AccessStepRow) async throws(StoreFailure) -> AccessStepRow
    /// The row of `id`.
    func step(_ id: StepID) async throws(StoreFailure) -> AccessStepRow?
    /// The row whose step-derived command is `command`.
    func step(command: CommandID) async throws(StoreFailure) -> AccessStepRow?
    /// The open row of a client, account, tool and argument digest.
    func openStep(client: ClientKey, account: AccountKey, tool: CommandTag, arguments: ArgumentDigest) async throws(StoreFailure) -> AccessStepRow?
    /// Every open row, oldest first.
    func openSteps() async throws(StoreFailure) -> [AccessStepRow]
    /// Moves `id` to `state` when it is in one of `from`; whether it moved.
    func moveStep(_ id: StepID, from: Set<StepState>, to state: StepState) async throws(StoreFailure) -> Bool
}

/// `agent.sqlite`'s `access_step` rows are the production step store.
extension AgentStatusStore: StepStore {
    /// Inserts the row.
    package func insertStep(_ row: AccessStepRow) async throws(StoreFailure) -> AccessStepRow {
        try await insertAccessStep(row)
    }

    /// The row of `id`.
    package func step(_ id: StepID) async throws(StoreFailure) -> AccessStepRow? {
        try await accessStep(id)
    }

    /// The row of `command`.
    package func step(command: CommandID) async throws(StoreFailure) -> AccessStepRow? {
        try await accessStep(command: command)
    }

    /// The open row matching the call.
    package func openStep(client: ClientKey, account: AccountKey, tool: CommandTag, arguments: ArgumentDigest) async throws(StoreFailure)
        -> AccessStepRow?
    {
        try await openAccessStep(client: client, account: account, tool: tool, arguments: arguments)
    }

    /// Every open row.
    package func openSteps() async throws(StoreFailure) -> [AccessStepRow] {
        try await openAccessSteps()
    }

    /// Compare-and-set of the state.
    package func moveStep(_ id: StepID, from: Set<StepState>, to state: StepState) async throws(StoreFailure) -> Bool {
        try await moveAccessStep(id, from: from, to: state)
    }
}

/// An account's homeserver clock (backbone 3.7, Law 14): a step's expiry is persisted as a `ServerInstant`, never a local
/// instant. The composition adapts each account's `ServerClockEstimate` through `ProcessAccess.serverTime(of:)`, which
/// asks the homeserver for a `Date` while this process has seen none for the account (CR-W12-114), so the reading may
/// wait for that one request.
package protocol AccessServerClock: Sendable {
    /// The homeserver's time now for `account`, unknown while no response carried a `Date`.
    func now(on account: AccountKey) async -> Knowledge<ServerInstant>
    /// The homeserver time now of the first registered account whose clock is known, for an entry that concerns no
    /// account (agent access 11; Law 14: never a local instant); `nil` while none is known.
    func nowOnAnyAccount() async -> ServerInstant?
}

extension AccessServerClock {
    /// No account is registered: nothing dates an entry of no account.
    package func nowOnAnyAccount() async -> ServerInstant? {
        nil
    }
}

/// The step bodies as a step's sheet opens them (agent access 4.7): the body of a row under the account's keys, `nil`
/// when it does not open with the row's own binding (damaged). Sealing stays the gateway's; this only opens, for the
/// readers that show what a step asks (the test host's `accessSteps` probe, which reads what the sheet draws).
package enum StepBodies {
    /// The body of `row` under `keys`, `nil` when it does not open with the row's own associated data.
    package static func open(_ row: AccessStepRow, keys: AccountAccessKeys) -> StepBody? {
        StepSealer.open(row, keys: keys)
    }
}

/// Seals and opens step bodies (agent access 4.3, 4.7): AES-GCM under the account's step key with the row's associated
/// data (`agent|access_step|body|<step><client><account><kind>`), so a body swapped in from another row never opens.
enum StepSealer {
    /// Seals `body` for `row`'s binding under `keys`.
    static func seal(_ body: StepBody, binding: [UInt8], keys: AccountAccessKeys) throws(ToolError) -> SealedStepBody {
        do {
            let sealed = try SealedToken.seal(Data(body.jsonValue().encoded()), keyBytes: keys.step, binding: Data(binding), prefix: .state)
            return SealedStepBody(bytes: Array(sealed.text.utf8))
        } catch {
            throw .internalFault(FaultReference.logged("a step body could not be sealed"))
        }
    }

    /// The body of `row`, or `nil` when it does not open with the row's own binding.
    static func open(_ row: AccessStepRow, keys: AccountAccessKeys) -> StepBody? {
        let token = SealedToken(text: String(decoding: row.body.bytes, as: UTF8.self))
        guard let plaintext = try? token.open(keyBytes: keys.step, binding: Data(row.bodyBinding), prefix: .state),
            let document = try? JSONDocument.parse(Array(plaintext))
        else {
            return nil
        }
        return try? StepBody(json: document.root)
    }

    /// The step's activation token (4.4, 4.8): 16 bytes of HMAC-SHA256 under the account's step key over the step id, so
    /// the agent can hand it to the client that made the step on every answer without storing it, and the body keeps
    /// only its SHA-256.
    static func activationToken(of step: StepID, keys: AccountAccessKeys) -> [UInt8] {
        Array(HMACSHA256.tag(key: keys.step, message: Array("fabric.agentAccess.stepActivation|\(step.hex)".utf8)).prefix(16))
    }

    /// The SHA-256 of `token`.
    static func hash(_ token: [UInt8]) -> [UInt8] {
        SHA256Digest.hash(token)
    }

    /// A step id derived from the call's `client_request_id` (6.3), or from the file step's id for a body step (4.7):
    /// 16 bytes of HMAC-SHA256 under the account's step key over the client, the account, the tool and the source.
    static func derivedStep(_ source: StepIDSource, client: ClientKey, account: AccountKey, tool: ToolName, keys: AccountAccessKeys) throws(ToolError)
        -> StepID
    {
        let named: String
        switch source {
        case .request(let id): named = "request|\(id.rawValue)"
        case .after(let step): named = "after|\(step.hex)"
        }
        let message = Array("fabric.agentAccess.step|\(client.hex)|\(account.rawValue)|\(tool.rawValue)|\(named)".utf8)
        guard let id = try? StepID(bytes: Array(HMACSHA256.tag(key: keys.step, message: message).prefix(16))) else {
            throw .internalFault(FaultReference.logged("a step identity was not 16 bytes"))
        }
        return id
    }

    /// The `CommandID` a step's command takes: 16 bytes of HMAC-SHA256 under the account's command key over the step id,
    /// so a restart between the answer and the submission still names the same command.
    static func command(of step: StepID, keys: AccountAccessKeys) throws(ToolError) -> CommandID {
        let message = Array("fabric.agentAccess.stepCommand|\(step.hex)".utf8)
        guard let id = try? CommandID(bytes: Array(HMACSHA256.tag(key: keys.command, message: message).prefix(16))) else {
            throw .internalFault(FaultReference.logged("a step's command identity was not 16 bytes"))
        }
        return id
    }
}

/// What a derived step id comes from (agent access 4.7).
enum StepIDSource: Sendable, Hashable {
    /// The call's `client_request_id`.
    case request(ClientRequestID)
    /// The file step this body step follows.
    case after(StepID)
}

/// The legacy URL elicitations each session sent (agent access 4.7): a fresh `elicitationId` per `elicitation/create`,
/// mapped back to its step in memory and only on the connection that received it, so when the step is answered
/// `notifications/elicitation/complete` goes with each such id to that session alone. Lost at an agent restart, like
/// the sessions themselves.
package actor StepElicitations {
    /// One sent elicitation.
    private struct Sent {
        /// The connection that received it.
        let connection: Int
        /// The step it opens.
        let step: StepID
    }

    /// The sent elicitations by id.
    private var sent: [String: Sent] = [:]
    /// The change feeds open now, each held only until its stream ends: the server opens them here, and the push
    /// routes yield into them too (8.6).
    package nonisolated let feeds: AccessChangeFeeds

    /// An empty registry yielding into `feeds`.
    package init(feeds: AccessChangeFeeds) {
        self.feeds = feeds
    }

    /// A fresh `elicitationId` (16 random bytes, base64url) for `step`, sent on `connection`.
    func issue(for step: StepID, on connection: Int) -> String {
        var generator = SystemRandomNumberGenerator()
        let id = Base64URL.encode(Data(RandomBytes.bytes(count: 16, using: &generator)))
        sent[id] = Sent(connection: connection, step: step)
        return id
    }

    /// The step `elicitationId` maps to, when it was sent on `connection`.
    package func step(of elicitationId: String, on connection: Int) -> StepID? {
        guard let entry = sent[elicitationId], entry.connection == connection else {
            return nil
        }
        return entry.step
    }

    /// `step` was answered or closed: each id sent for it completes on the connection that received it, once.
    func completed(_ step: StepID) {
        let done = sent.filter { $0.value.step == step }
        for (id, entry) in done {
            sent[id] = nil
            feeds.yield(.elicitationCompleted(elicitationId: id), toConnection: entry.connection)
        }
    }

    /// How many sent elicitations are mapped.
    package var mappedCount: Int {
        sent.count
    }

    /// How many change feeds are held, over every connection.
    package nonisolated var heldFeedCount: Int {
        feeds.count
    }
}
