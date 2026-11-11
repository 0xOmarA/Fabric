package import FabricCore
package import FabricStore

/// A command payload agent access may prepare (agent access 6.0, 6.3, CR-W12-50): the kind's registration, declared
/// beside the kind in its own package. `drafts.prepare` takes only such a payload, so a tool over an unregistered kind
/// does not compile.
///
/// Every value of a registered kind has its class, status, success, failure reasons and preview from the start, so a
/// later tool over a value no tool used yet edits no registration.
package protocol RegisteredCommandPayload: CommandPayload {
    /// The kind's success value, read back from committed data.
    associatedtype Success: KindSuccess

    /// The class this value acts in: an exhaustive switch over the payload's cases (agent access 4.2 rule 1).
    var actionClass: PayloadActionClass { get }
    /// What the user is shown before it is sent, with the Fabric line of a value whose class needs a step.
    var preview: CommandPreview { get }
    /// Which submission contexts may submit the kind.
    static var submission: SubmissionRule { get }
    /// Whether an allowed step's command is submitted by the app's step-consent submitter, not the agent.
    static var consent: ConsentRule { get }
    /// The kind's own failure reasons.
    static var failureReasons: [KindFailureReason] { get }
    /// The kind's own waits, each with what ends it, so no operation keeps an account demanded for ever.
    static var waits: [RegisteredWait] { get }
    /// The needs-user reasons the kind's own readings return (4.7): the reader passes on no other, and AA-T16 checks
    /// each one's destination and answer.
    static var needsUserReasons: [RegisteredNeedsUser] { get }
    /// How an imported command of the kind is cancelled.
    static var cancelRule: CancelRule { get }
    /// The kind's reading of an imported command whose intent row exists, from committed data.
    static func reading(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> KindReading<Success>
    /// The kind's reading of an imported command `payload` with no live intent row, `after` a success the engine
    /// deleted (DC 5.1) or with no intent of the command's ID ever deleted (a kind whose import is its effect): the
    /// kind's own committed data for that payload says whether it succeeded. `OperationStatusReader` passes the payload
    /// `AgentCommands` kept at import; a cancelled or failed intent's deletion is read from the kept end and never
    /// reaches the kind.
    static func reading(afterIntentOf command: CommandID, payload: Self, after: AfterIntent, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> FinishedReading<Success>
    /// What a failed intent's shared terminal reason means for command `payload`: one of the kind's `failureReasons`
    /// (the server's 403 is `not_permitted`), read against committed data where the kind needs it, or the shared reason
    /// itself. The reader asks it for a live failed row and for one deleted after it failed alike, so a dismissal keeps
    /// the failure's meaning.
    static func failure(of reason: TerminalReason, payload: Self, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> FailureMeaning
    /// The preview of an imported command, read back from its intent (the park and record sheets' "Requested by" block,
    /// agent access 4.7).
    static func preview(of intent: IntentHeader, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> PreviewLookup
}

extension RegisteredCommandPayload {
    /// None: the kind needs the user only when its own intent parks, which the reader reads itself.
    package static var needsUserReasons: [RegisteredNeedsUser] {
        []
    }
}

/// A preview read back from an intent.
package enum PreviewLookup: Sendable, Hashable {
    /// The command's preview.
    case preview(CommandPreview)
    /// The intent's payload does not carry what the preview shows (a kind whose intent rewrote it).
    case unavailable
}

/// Why an imported command has no live intent row of its ID.
package enum AfterIntent: Sendable {
    /// Its intent succeeded (and the engine deleted it, or kept it for display); its last state.
    case succeeded(FinalIntentState)
    /// No intent of its ID was deleted: the kind's import was its effect, or it made none.
    case noIntent
}

/// What a terminal reason means for a kind.
package enum FailureMeaning: Sendable, Hashable {
    /// One of the kind's registered reasons.
    case registered(KindFailureReason)
    /// The shared reason, as it is.
    case shared
}

/// What a kind's own data says about an imported command whose intent row is gone, or whose succeeded row is kept.
package enum FinishedReading<Success: KindSuccess>: Sendable {
    /// It succeeded with this value.
    case succeeded(Success)
    /// The request was made, but the kind's data does not show its effect yet (a membership the next sync confirms, a
    /// dependent send still on its way): the operation still runs.
    case notYetVisible
    /// A dependent send the command queued waits for the user in Fabric (a direct chat's first message held by the
    /// identity gate or the unverified-devices policy): a reason the kind declares in `needsUserReasons`.
    case needsUser(NeedsUserReason)
    /// A dependent send the command queued ended without being sent, for a reason the kind registered.
    case failed(KindFailureReason)
    /// The kind's data does not name it.
    case unknown
}

/// What a kind's own reading of an imported command found (agent access 6.3); the reader combines it with the intent's
/// state. For a succeeded intent every case but `followIntent` is the operation's status as it is: a kind whose command
/// queues a dependent send (a direct chat created with its first message) is running, waiting, needs the user or
/// failed after its own intent succeeded, until that send has its end.
package enum KindReading<Success: KindSuccess>: Sendable {
    /// The intent's state decides: running while live, the shared terminal reason when failed.
    case followIntent
    /// Running, with progress.
    case running(KindProgress)
    /// Waiting for something that ends by itself.
    case waiting(WaitReasonName)
    /// A record the kind drives, or an intent it queued, needs the user: a reason the kind declares in
    /// `needsUserReasons`.
    case needsUser(NeedsUserReason)
    /// Done, with the kind's success value.
    case succeeded(Success)
    /// Failed for a reason the kind registered.
    case failed(KindFailureReason)
}

/// Which submission contexts may submit a kind (agent access 4.2 rule 6).
package enum SubmissionRule: Sendable, Hashable {
    /// A plan, a step or a raised submission, by the payload's class.
    case anyContext
    /// Only `QueryContext.local`: the kind changes nothing for anyone else, and every value is `read`.
    case localOnly
}

/// Whether a kind's allowed step is submitted by the app (agent access 4.7).
package enum ConsentRule: Sendable, Hashable {
    /// The agent submits it.
    case agentSubmits
    /// The app's `StepConsentSubmitter` submits it (a destructive change needing the user's consent).
    case needsConsent
}

/// A wait a kind registers and what ends it (agent access 2.4).
package struct RegisteredWait: Sendable, Hashable {
    /// The wire reason.
    package let reason: WaitReasonName
    /// What ends the wait by itself.
    package let bound: String

    /// A wait from its parts.
    package init(reason: WaitReasonName, bound: String) {
        self.reason = reason
        self.bound = bound
    }
}

/// How an imported command of a kind is cancelled (agent access 7.3): through the cancel route only.
package enum CancelRule: Sendable, Hashable {
    /// It cannot be cancelled once imported; only withdrawn while queued.
    case beforeImportOnly
    /// By submitting a command of this kind that names the operation (`sync.cancelOutgoing` for a send).
    case command(CommandKindID)
}

/// What the user would be shown before a command is sent (agent access 4.2 rule 4, 6.3).
package struct CommandPreview: Sendable, Hashable {
    /// The labelled rows.
    package let rows: [PreviewRow]
    /// Fabric's line for a value whose class needs a Fabric-side step.
    package let stepLine: StepLine

    /// A preview from its parts.
    package init(rows: [PreviewRow], stepLine: StepLine) {
        self.rows = rows
        self.stepLine = stepLine
    }
}

/// One labelled row of a preview.
package struct PreviewRow: Sendable, Hashable {
    /// The label, a Fabric constant ("Conversation", "Person", "Change").
    package let label: String
    /// The value.
    package let value: PreviewValue

    /// A row from its parts.
    package init(label: String, value: PreviewValue) {
        self.label = label
        self.value = value
    }
}

/// A preview row's value: identifiers and Fabric constants only, so a preview never carries text the agent wrote
/// except through the command's own content, which the sheet draws.
package enum PreviewValue: Sendable, Hashable {
    /// A conversation.
    case conversation(RoomId)
    /// A person.
    case person(UserId)
    /// A Fabric constant ("Join", "Remove from the conversation").
    case fabric(String)
    /// The command's own message content, drawn by the sheet from the sealed command.
    case messageContent
}

/// Fabric's line for a value whose class needs a step.
package enum StepLine: Sendable, Hashable {
    /// No step-class value.
    case none
    /// This line ("This invites someone to a conversation.").
    case line(String)
}
