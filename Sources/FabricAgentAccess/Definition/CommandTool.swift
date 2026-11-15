package import FabricCore
package import FabricRuntime
package import FabricStore
package import FabricWork

/// A tool that changes something (agent access 5.3): its body plans a command and the framework checks, submits,
/// follows and reports it. The body has no submitter, so it cannot act before the framework's checks (5.4); the
/// output is always an `OperationReport`, so every command tool answers with a handle `get_operation` can follow.
package protocol CommandTool: AccessTool where Output == OperationReport<Outcome> {
    /// What a succeeded operation made (an event, a conversation, a membership).
    associatedtype Outcome: ToolOutput
    /// Plans the command; it cannot submit.
    static func plan(_ input: Input, _ context: CommandContext) async throws(ToolError) -> CommandPlan<Outcome>
    /// Rebuilds the outcome of a succeeded operation from committed data alone: the kind's registered success and
    /// store reads. A call's own follow-up, `get_operation` after a restart or from another connection, and every
    /// report use it, so no outcome depends on memory of the call that started the operation.
    static func outcome(of operation: FinishedOperation, _ context: OutcomeContext) async throws(ToolError) -> Outcome
}

/// Handed to command bodies (agent access 5.4): the reads a query has, the generic command builder and the interaction
/// route. No member submits.
package struct CommandContext: Sendable {
    /// The same reads a query has; `raised` is always absent here.
    package let reads: QueryContext
    /// Builds `PreparedCommand` values from any registered engine command payload (6.0).
    package let drafts: CommandDrafts
    /// How this request can be asked a question (4.7), chosen from its `RequestPeer`.
    package let interaction: Interaction
    /// The files step 11 staged for this call, by field (7.7); a file the plan does not take is deleted at the end of
    /// the call.
    package let files: StagedFiles
}

/// What a command body returns (agent access 5.3). When the operation is done is the command kind's own registered
/// status (6.3), so a plan carries no completion closure. A payload whose class needs a step (4.2) has only the step
/// plan: `.submit` of one is refused as `internal_fault`.
package enum CommandPlan<Outcome: ToolOutput>: Sendable {
    /// Submit `command`, first taking one token of each extra rate class in `charges` (`newConversation`); if one is
    /// refused, nothing is submitted.
    case submit(PreparedCommand, charges: [AccessRateClass])
    /// Ask `step` in Fabric's step sheet first (4.7): the framework stores the step and `command` sealed together,
    /// submits nothing and answers with the operation, whose `CommandID` comes from the step id; the command is
    /// submitted once the user allows it and the allow check passes. The charges are taken when the step is stored. The
    /// framework stores `.shown` for a payload whose class needs a step, whatever `step` says.
    case afterFabricStep(FabricStep, PreparedCommand, charges: [AccessRateClass])
    /// The requested state already holds: no command, a `succeeded` report with `already_done: true` and no handle.
    case alreadyDone(Outcome)

    /// Submit `command` with no extra charge.
    package static func submit(_ command: PreparedCommand) -> CommandPlan {
        .submit(command, charges: [])
    }

    /// Ask `step` before submitting `command`, with no extra charge.
    package static func afterFabricStep(_ step: FabricStep, _ command: PreparedCommand) -> CommandPlan {
        .afterFabricStep(step, command, charges: [])
    }

    /// The command the plan submits or asks about; `nil` when nothing needs doing.
    package var prepared: PreparedCommand? {
        switch self {
        case .submit(let command, _), .afterFabricStep(_, let command, _): command
        case .alreadyDone: nil
        }
    }
}

/// A succeeded operation as committed data shows it (agent access 5.3), built by the framework from
/// `OperationStatusReader`'s status and the command's origin.
package struct FinishedOperation: Sendable {
    /// The operation's command.
    package let id: CommandID
    /// The client, tool and argument digest in the command's `.agentAccess` origin.
    package let origin: AgentAccessOrigin
    /// The account it ran on.
    package let account: AccountKey
    /// The kind's registered success value, opaque until its payload type opens it.
    package let success: RegisteredSuccess

    /// A finished operation from its parts; only the framework builds one.
    init(id: CommandID, origin: AgentAccessOrigin, account: AccountKey, success: RegisteredSuccess) {
        self.id = id
        self.origin = origin
        self.account = account
        self.success = success
    }

    /// The success value of `Payload`'s kind (`SendRoomEventCommand.Success`: room and event), or `internal_fault` when
    /// the operation was of another kind or its value does not decode.
    package func result<Payload: RegisteredCommandPayload>(as payload: Payload.Type) throws(ToolError) -> Payload.Success {
        guard success.kind == Payload.kind, let value = try? success.decoded(as: Payload.Success.self) else {
            throw .internalFault(FaultReference.logged("an operation's success was read as another kind's"))
        }
        return value
    }
}

/// What `outcome(of:)` may use (agent access 5.3): the reads of the operation's account and the origin client's token
/// sealer, so an outcome can carry a cursor bound to that client. No member submits.
package struct OutcomeContext: Sendable {
    /// Store reads through the grant's resolver.
    package let reads: AccountReads
    /// The client the operation's origin names, which is always the caller (4.8).
    package let client: ClientKey
    /// The source of the account's keys, for `tokens()`.
    private let keys: any AccessKeySource

    /// A context; only the framework builds one.
    init(reads: AccountReads, client: ClientKey, keys: any AccessKeySource) {
        self.reads = reads
        self.client = client
        self.keys = keys
    }

    /// Seals tokens for the origin client on the operation's account.
    package func tokens() async throws(ToolError) -> AccessTokens {
        AccessTokens(client: client, account: reads.grant.account, keys: try await keys.keys(for: reads.grant.account))
    }
}
