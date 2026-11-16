package import FabricCore
package import FabricJSON
package import FabricRuntime
package import FabricStore
package import FabricWork

/// One account's command side as the framework reaches it (agent access 6.1, 6.3): the inbox submitter, what
/// committed data says about a command, one sender read for a sender-dependent class, and the account's change
/// wakeups. The agent's composition backs it with `ProcessAccess.submitter(for:)`, `OperationStatusReader` over the
/// account's readers and inbox, and `CommitWait` (W12.7e); the framework tests back it with an in-process double. It
/// reads only committed data, so it answers the same in every ownership state.
package protocol AccountOperations: Sendable {
    /// Durably records `command` in the account's inbox; returns after the inbox commit.
    func submit(_ command: Command) async throws(CommandSubmitFailure) -> CommandReceipt
    /// What committed data says about command `id`: its kind, its origin and payload from the inbox row, the import
    /// tombstone or the intent, and its status through `OperationStatusReader`.
    func operation(_ id: CommandID) async throws(StoreFailure) -> OperationLookupResult
    /// Who sent `event` in `room`, as the store knows it (the one read of a sender-dependent class, 4.2).
    func sender(of event: EventId, in room: RoomId) async throws(StoreFailure) -> EventSender
    /// A coalesced wakeup at every commit of the account's store or inbox, from now on: a tracked stream, so a
    /// follow-up parks at a tracked wait between changes and never polls (6.3).
    func changes() -> TrackedStream<Void>
}

/// What committed data says about a command.
package enum OperationLookupResult: Sendable, Hashable {
    /// The command, found in the inbox, the import tombstone or the intent.
    case found(OperationRecord)
    /// Nothing names it: never submitted here, or long gone.
    case unknown
}

/// One command as committed data shows it (agent access 4.8, 6.3).
package struct OperationRecord: Sendable, Hashable {
    /// The command.
    package let command: CommandID
    /// Its kind.
    package let kind: CommandKindID
    /// Where it came from: an operation is answered only for the client an `.agentAccess` origin names.
    package let origin: CommandOrigin
    /// Its payload as submitted, when committed data still holds it (the cancel route builds a kind's cancel value
    /// from it).
    package let payload: JSONValue?
    /// Its status.
    package let status: KindStatus
    /// Where the user's answer stands, for an operation a Fabric-side step still holds or ended (4.7); `nil` otherwise.
    package let approval: StepApproval?

    /// A record from its parts.
    package init(command: CommandID, kind: CommandKindID, origin: CommandOrigin, payload: JSONValue?, status: KindStatus, approval: StepApproval? = nil) {
        self.command = command
        self.kind = kind
        self.origin = origin
        self.payload = payload
        self.status = status
        self.approval = approval
    }
}

/// The sender of an event, as the store knows it.
package enum EventSender: Sendable, Hashable {
    /// This user sent it.
    case user(UserId)
    /// The store does not hold the event (a sender-dependent class then resolves to its `others` class).
    case unknown
}

/// Where the framework finds an account's command side (agent access 6.1): the agent's composition opens it through
/// `ProcessAccess`, which works whoever owns the account.
package protocol OperationsSource: Sendable {
    /// The command side of `account`; a removed account is `account_not_found`, an unreadable one `account_unavailable`.
    func operations(for account: AccountKey) async throws(ToolError) -> any AccountOperations
}

/// The operation index of `agent.sqlite` (`access_operation`, agent access 4.3): the tool and account of each
/// operation, which `get_operation` uses to choose the tool whose `outcome(of:)` rebuilds the outcome. It grants nothing.
package protocol OperationIndex: Sendable {
    /// Records `entry` before its command is submitted.
    func record(_ entry: AccessOperationEntry) async throws(StoreFailure)
    /// The entry of `command`, absent when none was written or it was trimmed.
    func entry(of command: CommandID) async throws(StoreFailure) -> AccessOperationEntry?
}

/// `agent.sqlite`'s `access_operation` rows are the production index.
extension AgentStatusStore: OperationIndex {
    /// Records `entry`.
    package func record(_ entry: AccessOperationEntry) async throws(StoreFailure) {
        try await recordAccessOperation(entry)
    }

    /// The entry of `command`.
    package func entry(of command: CommandID) async throws(StoreFailure) -> AccessOperationEntry? {
        try await accessOperation(command)
    }
}
