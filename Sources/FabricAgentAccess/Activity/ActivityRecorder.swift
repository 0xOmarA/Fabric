package import FabricCore
internal import FabricJSON
internal import FabricMCP
package import FabricRuntime
package import FabricStore
internal import Synchronization
internal import os

/// What one call left for step 16 to record (agent access 5.9 step 16, 11): filled in by the steps as they run, so the
/// server records the account and conversation the call acted on without any step returning them. A call that stops
/// before step 8 names no account.
package final class CallAudit: Sendable {
    /// The facts so far.
    private let facts = Mutex(AuditFacts())
    /// The error the call answered, when it failed or was refused.
    private let error = Mutex<ToolError?>(nil)

    /// An empty audit.
    package init() {}

    /// The call answered `failure` (a resource read maps it to its JSON-RPC code, 10.1).
    func failed(_ failure: ToolError) {
        error.withLock { $0 = failure }
    }

    /// The error the call answered, if it failed.
    package var failure: ToolError? {
        error.withLock { $0 }
    }

    /// Step 8 resolved `account`.
    func resolved(_ account: AccountKey?) {
        facts.withLock { $0.account = account }
    }

    /// Step 10 resolved `room`.
    func conversation(_ room: RoomId) {
        facts.withLock { $0.conversation = $0.conversation ?? room }
    }

    /// Step 14 submitted or joined `operation`.
    func operation(_ operation: CommandID) {
        facts.withLock { $0.operation = operation }
    }

    /// The facts.
    package var snapshot: AuditFacts {
        facts.withLock { $0 }
    }
}

/// The audit's facts.
package struct AuditFacts: Sendable, Hashable {
    /// The account the call acted on.
    package var account: AccountKey?
    /// The first conversation it resolved.
    package var conversation: RoomId?
    /// The operation it started.
    package var operation: CommandID?
    /// The message whose attachment a media read read (9).
    package var event: EventId?
    /// How many bytes a media read returned (9): a size Fabric measured, never content.
    package var bytes: Int64?

    /// Facts from their parts; a call starts with none.
    package init(account: AccountKey? = nil, conversation: RoomId? = nil, operation: CommandID? = nil, event: EventId? = nil, bytes: Int64? = nil) {
        self.account = account
        self.conversation = conversation
        self.operation = operation
        self.event = event
        self.bytes = bytes
    }
}

/// One call to record (agent access 11).
package struct CallActivity: Sendable, Hashable {
    /// The client.
    package let client: ClientKey
    /// The catalog's tool name, never echoed from the request.
    package let tool: ToolName
    /// Whether the call is listed or counted.
    package let counting: ActivityCounting
    /// The outcome.
    package let outcome: ActivityOutcome
    /// What the steps resolved.
    package let facts: AuditFacts

    /// An activity.
    package init(client: ClientKey, tool: ToolName, counting: ActivityCounting, outcome: ActivityOutcome, facts: AuditFacts) {
        self.client = client
        self.tool = tool
        self.counting = counting
        self.outcome = outcome
        self.facts = facts
    }
}

/// Whether a call gets its own row or raises an hour's count (agent access 11).
package enum ActivityCounting: Sendable, Hashable {
    /// A call that changed or tried to change something, or a refusal: one row.
    case listed
    /// A read: one row per client, account, tool, conversation and hour. (A refusal of a client with no grant is
    /// counted too, but in memory first: `recordRefusals`.)
    case counted
}

/// Where step 16 records (agent access 11): one write per call in `agent.sqlite`. A failure to write is logged as an
/// `error` and never fails the call.
package protocol ActivityRecorder: Sendable {
    /// Records `activity`.
    func record(_ activity: CallActivity) async
    /// Adds the refusals a client with no grant collected since its last write (4.4 step 2: at most one write per 10
    /// minutes per client), each to its account-less counted row, in one write.
    func recordRefusals(_ refusals: [RefusalCount]) async
}

/// Refusals of one client with no grant (unapproved or denied), one tool and one code, counted in memory since the
/// client's last write (agent access 4.4 step 2, 11).
package struct RefusalCount: Sendable, Hashable {
    /// The client.
    package let client: ClientKey
    /// The catalog's tool name.
    package let tool: ToolName
    /// The refusal's code.
    package let code: String
    /// How many, at least 1.
    package let count: Int64

    /// A count.
    package init(client: ClientKey, tool: ToolName, code: String, count: Int64) {
        self.client = client
        self.tool = tool
        self.code = code
        self.count = count
    }
}

/// The production recorder (agent access 11): listed rows with their targets sealed under the account's sealing key
/// for their own seq, counted rows keyed by a digest of the conversation under the account's activity key, times on
/// the account's homeserver clock; each write is announced through `signal` (`agentStatusChanged`, at most once a
/// second).
package struct AgentStoreActivity: ActivityRecorder {
    /// The store.
    private let store: AgentStatusStore
    /// The accounts' keys.
    private let sealing: any AccountSealingSource
    /// Each account's homeserver clock.
    private let clock: any AccessServerClock
    /// The app's refresh signal.
    private let signal: ActivitySignal
    /// Told of each listed row whose operation had not ended (`ActivitySettler.opened`).
    private let opened: (@Sendable (OpenActivity) async -> Void)?

    /// A recorder into `store`, announcing its writes through `signal` and handing each row left open to `opened`.
    package init(
        store: AgentStatusStore, sealing: any AccountSealingSource, clock: any AccessServerClock, signal: ActivitySignal,
        opened: (@Sendable (OpenActivity) async -> Void)? = nil
    ) {
        self.store = store
        self.sealing = sealing
        self.clock = clock
        self.signal = signal
        self.opened = opened
    }

    /// Records `activity` in one write.
    package func record(_ activity: CallActivity) async {
        let account = activity.facts.account
        var at: ServerInstant?
        if let account, case .known(let now) = await clock.now(on: account) {
            at = now
        } else if account == nil {
            at = await clock.nowOnAnyAccount()
        }
        let record = ActivityRecord(
            client: activity.client, account: account, tool: activity.tool.rawValue, outcome: activity.outcome, operation: activity.facts.operation, at: at)
        let keys = account.map { AccessKeyring(account: $0, source: sealing) }
        let detail = Self.detail(of: activity.facts)
        var sealer: (@Sendable (Int64) throws(StoreFailure) -> SealedBlob)?
        if let keys {
            sealer = { seq throws(StoreFailure) -> SealedBlob in
                try keys.seal(detail, column: .activityDetail, rowKey: Array(String(seq).utf8))
            }
        }
        do {
            switch activity.counting {
            case .listed:
                let seq = try await store.appendActivity(record, detail: sealer)
                if let opened, let operation = activity.facts.operation, activity.outcome == .inProgress || activity.outcome == .asked {
                    let sealed = try sealer?(seq)
                    await opened(
                        OpenActivity(
                            seq: seq, client: activity.client, account: account, tool: activity.tool.rawValue, outcome: activity.outcome, operation: operation,
                            detail: sealed))
                }
            case .counted:
                var digest: String?
                if let room = activity.facts.conversation, let keys {
                    digest = Hexadecimal.encode(Array(try keys.mac(.activity, over: Array(room.rawValue.utf8)).bytes.prefix(16)))
                }
                try await store.countActivity(record, aggregate: ActivityAggregate(record, conversation: digest), detail: sealer)
            }
        } catch {
            Log.agentAccess.error("an agent-access activity row could not be written: \(cases: error)")
            return
        }
        await signal.changed()
    }

    /// Adds `refusals` to their account-less rows in one write, announced like any other.
    package func recordRefusals(_ refusals: [RefusalCount]) async {
        guard !refusals.isEmpty else {
            return
        }
        let at = await clock.nowOnAnyAccount()
        let counts = refusals.compactMap { refusal in
            AccountlessCount(client: refusal.client, tool: refusal.tool.rawValue, outcome: .refused(code: refusal.code), count: refusal.count, at: at)
        }
        guard !counts.isEmpty else {
            return
        }
        do {
            try await store.countActivity(counts)
        } catch {
            Log.agentAccess.error("agent-access refusal counts could not be written: \(cases: error)")
            return
        }
        await signal.changed()
    }

    /// The sealed detail: the target references (conversation, operation, the message of a media read) and the size a
    /// media read returned, never text: the pane names the file from the message at display time (11).
    static func detail(of facts: AuditFacts) -> [UInt8] {
        var object = JSONObject()
        if let room = facts.conversation {
            object["conversation"] = .string(room.rawValue)
        }
        if let operation = facts.operation {
            object["operation"] = .string(Hexadecimal.encode(operation.bytes))
        }
        if let event = facts.event {
            object["event"] = .string(event.rawValue)
        }
        if let bytes = facts.bytes {
            object["size_bytes"] = .number(JSONNumber(bytes))
        }
        return JSONValue.object(object).encoded()
    }
}

/// The outcome step 16 records for a finished call.
enum ActivityOutcomes {
    /// The codes of a refused call (agent access 11: "per refused call (approval, scope, gate, rate, encrypted
    /// conversations excluded, file location)"), whatever step refused it: the approval codes of step 2, the scope of
    /// steps 3 and 6, the in-flight bounds of step 4 and the waits', the rates and quotas of steps 5, 11 and 14, the
    /// account and room gates of steps 7 and 10, the encrypted-conversations filter (4.10) and the file locations of
    /// step 11. Every other error is a failure of a call that ran.
    static let refusalCodes: Set<String> = [
        ToolError.clientNotApproved(RequestCode.random()).code, ToolError.clientDenied.code, ToolError.clientUnidentifiable.code,
        ToolError.scopeInsufficient(.read).code, ToolError.rateLimited(retryAfter: .zero).code, ToolError.busy(retryAfter: .zero).code,
        ToolError.tooManyWaits.code, ToolError.notSupported(GateFact(text: "")).code, ToolError.needsFullAccount(GateFact(text: "")).code,
        ToolError.factsUnknown(GateFact(text: "")).code, ToolError.notPermittedInConversation(GateFact(text: "")).code,
        ToolError.fileNotAllowed(.hidden).code, "encrypted_conversations_excluded",
    ]

    /// The outcome of `outcome`: `refused(code)` for a refusal, `failed(code)` for any other tool error, `pending` for a
    /// step or confirmation that asked the client; for a call that started or joined an operation
    /// (`startedOperation`), the operation's state as its report says it, so the log never says Done before it is
    /// done: `asked` while the user's approval is awaited, `inProgress` while it is queued, running or waiting otherwise,
    /// and how it ended once it did; succeeded otherwise.
    static func of(_ outcome: CallOutcome, startedOperation: Bool) -> ActivityOutcome {
        switch outcome {
        case .fault: return .failed(code: "protocol")
        case .inputRequired: return startedOperation ? .asked : .pending
        case .complete(let body):
            switch body.status {
            case .success:
                guard startedOperation, case .object(let report)? = body.structured else {
                    return .succeeded
                }
                return reported(report)
            case .error:
                return refusalCodes.contains(code(of: body)) ? .refused(code: code(of: body)) : .failed(code: code(of: body))
            }
        }
    }

    /// The outcome an operation report says: its state, with the approval's when one is present.
    static func reported(_ report: JSONObject) -> ActivityOutcome {
        var approval: String?
        if case .object(let object)? = report["approval"], case .string(let state)? = object["state"] {
            approval = state
        }
        guard case .string(let state)? = report["state"] else {
            return .succeeded
        }
        switch state {
        case "queued", "running", "waiting":
            return approval == ApprovalReport.waitingCode ? .asked : .inProgress
        case "cancelled":
            switch approval {
            case ApprovalReport.refusedCode: return .notDone(.refused)
            case ApprovalReport.timedOutCode: return .notDone(.timedOut)
            case ApprovalReport.withdrawnCode: return .notDone(.withdrawn)
            default: return .cancelled
            }
        case "failed":
            if case .object(let failure)? = report["failure"], case .string(let code)? = failure["code"] {
                return .failed(code: code)
            }
            return .failed(code: "unknown")
        default:
            return .succeeded
        }
    }

    /// The error code a tool error's `_meta` object names.
    private static func code(of body: ToolResultBody) -> String {
        guard case .object(let error)? = body.meta["app.fabric/error"], case .string(let code)? = error["code"] else {
            return "unknown"
        }
        return code
    }
}
