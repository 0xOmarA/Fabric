package import FabricJSON

/// What a tool changes (agent access 5.7). Annotations, the default rate class and the default latency class derive
/// from it, so nobody writes an MCP hint by hand.
package enum ToolEffect: Sendable, Hashable {
    /// Reads Fabric's own records (accounts, operations).
    case readsLocalState
    /// Reads conversations, people or the directory: content from the open Matrix world.
    case reads
    /// Reads and blocks up to a bound (`wait_for_events`).
    case waits
    /// Submits a durable command.
    case command(CommandEffect)

    /// The rate class a tool of this effect takes unless it names its own (5.7's table).
    package var defaultRate: AccessRateClass {
        switch self {
        case .readsLocalState, .reads: .read
        case .waits: .wait
        case .command(.adds), .command(.removes): .send
        case .command(.reachesState): .membership
        case .command(.replaces): .roomSettings
        }
    }

    /// The latency class a tool of this effect is benched in unless it names its own (14).
    package var defaultLatency: LatencyClass {
        switch self {
        case .readsLocalState, .reads: .storeRead
        case .waits: .wait
        case .command: .commandToInbox
        }
    }

    /// The MCP hints of 5.7's table, before a raising rule's effect is taken into account.
    package var hints: ToolHints {
        switch self {
        case .readsLocalState: ToolHints(readOnly: true, destructive: nil, idempotent: nil, openWorld: false)
        case .reads, .waits: ToolHints(readOnly: true, destructive: nil, idempotent: nil, openWorld: true)
        case .command(let effect): effect.hints
        }
    }
}

/// What a command does (agent access 5.7).
package enum CommandEffect: Sendable, Hashable {
    /// Adds something new (a message, a conversation).
    case adds
    /// Brings a state about; repeating it changes nothing (join, accept an invitation).
    case reachesState
    /// Replaces a value (a name).
    case replaces
    /// Withdraws or removes something (cancel a queued send; later: leave, redact).
    case removes

    /// The hints of a tool that may have this effect.
    package var hints: ToolHints {
        switch self {
        case .adds: ToolHints(readOnly: false, destructive: false, idempotent: false, openWorld: true)
        case .reachesState: ToolHints(readOnly: false, destructive: false, idempotent: true, openWorld: true)
        case .replaces, .removes: ToolHints(readOnly: false, destructive: true, idempotent: true, openWorld: true)
        }
    }
}

/// The MCP tool annotations Fabric derives (agent access 5.7); an absent hint is omitted from the wire.
package struct ToolHints: Sendable, Hashable {
    /// `readOnlyHint`.
    package let readOnly: Bool
    /// `destructiveHint`, omitted for read-only tools.
    package let destructive: Bool?
    /// `idempotentHint`, omitted for read-only tools.
    package let idempotent: Bool?
    /// `openWorldHint`.
    package let openWorld: Bool

    /// The `annotations` object, with the title in it.
    package func annotations(title: String) -> JSONValue {
        var object: JSONObject = ["title": .string(title), "readOnlyHint": .bool(readOnly)]
        if let destructive {
            object["destructiveHint"] = .bool(destructive)
        }
        if let idempotent {
            object["idempotentHint"] = .bool(idempotent)
        }
        object["openWorldHint"] = .bool(openWorld)
        return .object(object)
    }
}

/// A token-bucket class of agent access 12.1: the limits are constants here, so a later tool picks a class and no
/// tool states a number.
package enum AccessRateClass: String, Sendable, Hashable, CaseIterable {
    /// Store and resource reads.
    case read
    /// Reads that ask the homeserver.
    case homeserverRead
    /// Waits, bounded by count rather than a bucket (12.2).
    case wait
    /// Sends.
    case send
    /// Conversations created (an extra charge).
    case newConversation
    /// Joins and invitation answers.
    case membership
    /// Profile changes.
    case profile
    /// Conversation settings.
    case roomSettings
    /// Files read from this Mac.
    case upload

    /// The bucket of this class, or `nil` for `wait`, which is bounded by count (12.2).
    package var bucket: BucketLimit? {
        switch self {
        case .read: BucketLimit(burst: 60, refill: 600, per: .minute)
        case .homeserverRead: BucketLimit(burst: 10, refill: 60, per: .minute)
        case .wait: nil
        case .send: BucketLimit(burst: 10, refill: 30, per: .minute)
        case .newConversation: BucketLimit(burst: 10, refill: 10, per: .day)
        case .membership: BucketLimit(burst: 5, refill: 20, per: .hour)
        case .profile: BucketLimit(burst: 5, refill: 5, per: .hour)
        case .roomSettings: BucketLimit(burst: 5, refill: 20, per: .hour)
        case .upload: BucketLimit(burst: 2, refill: 20, per: .hour)
        }
    }

    /// The daily quota of this class, which a restart does not reset (12.1), or `nil` when it has none.
    package var dailyQuota: Int64? {
        switch self {
        case .send: 1_000
        case .newConversation: 10
        case .read, .homeserverRead, .wait, .membership, .profile, .roomSettings, .upload: nil
        }
    }
}

/// One bucket's constants: `burst` tokens at most, `refill` tokens per `per`.
package struct BucketLimit: Sendable, Hashable {
    /// The most tokens the bucket holds.
    package let burst: Int64
    /// Tokens added per period.
    package let refill: Int64
    /// The period.
    package let per: RefillPeriod

    /// The time one token takes to come back.
    package var tokenInterval: Duration {
        per.duration / Int(refill)
    }
}

/// A refill period.
package enum RefillPeriod: Sendable, Hashable {
    /// A minute.
    case minute
    /// An hour.
    case hour
    /// A day.
    case day

    /// Its length.
    package var duration: Duration {
        switch self {
        case .minute: .seconds(60)
        case .hour: .seconds(3_600)
        case .day: .seconds(86_400)
        }
    }
}
