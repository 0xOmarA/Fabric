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

    /// An empty audit.
    package init() {}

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
    /// A read (or an unapproved client's refusal): one row per client, account, tool, conversation and hour.
    case counted
}

/// Where step 16 records (agent access 11): one write per call in `agent.sqlite`. A failure to write is logged as an
/// `error` and never fails the call.
package protocol ActivityRecorder: Sendable {
    /// Records `activity`.
    func record(_ activity: CallActivity) async
}

/// The production recorder (agent access 11): listed rows with their targets sealed under the account's sealing key
/// for their own seq, counted rows keyed by a digest of the conversation under the account's activity key, times on
/// the account's homeserver clock.
package struct AgentStoreActivity: ActivityRecorder {
    /// The store.
    private let store: AgentStatusStore
    /// The accounts' keys.
    private let sealing: any AccountSealingSource
    /// Each account's homeserver clock.
    private let clock: any AccessServerClock

    /// A recorder into `store`.
    package init(store: AgentStatusStore, sealing: any AccountSealingSource, clock: any AccessServerClock) {
        self.store = store
        self.sealing = sealing
        self.clock = clock
    }

    /// Records `activity` in one write.
    package func record(_ activity: CallActivity) async {
        let account = activity.facts.account
        let at: ServerInstant? = account.flatMap { key in
            if case .known(let now) = clock.now(on: key) { return now }
            return nil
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
                _ = try await store.appendActivity(record, detail: sealer)
            case .counted:
                var digest: String?
                if let room = activity.facts.conversation, let keys {
                    digest = GrantHex.text(Array(try keys.mac(.activity, over: Array(room.rawValue.utf8)).bytes.prefix(16)))
                }
                try await store.countActivity(record, aggregate: ActivityAggregate(record, conversation: digest), detail: sealer)
            }
        } catch {
            Log.agentAccess.error("an agent-access activity row could not be written: \(String(describing: error), privacy: .public)")
        }
    }

    /// The sealed detail: the target references (conversation, operation), never text.
    static func detail(of facts: AuditFacts) -> [UInt8] {
        var object = JSONObject()
        if let room = facts.conversation {
            object["conversation"] = .string(room.rawValue)
        }
        if let operation = facts.operation {
            object["operation"] = .string(GrantHex.text(operation.bytes))
        }
        return JSONValue.object(object).encoded()
    }
}

/// The outcome step 16 records for a finished call.
enum ActivityOutcomes {
    /// The outcome of `outcome`: its error code when it is a tool error, else succeeded (a step or confirmation that
    /// asked the client is pending).
    static func of(_ outcome: CallOutcome) -> ActivityOutcome {
        switch outcome {
        case .fault: .failed(code: "protocol")
        case .inputRequired: .pending
        case .complete(let body):
            switch body.status {
            case .success: .succeeded
            case .error: .failed(code: code(of: body))
            }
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
