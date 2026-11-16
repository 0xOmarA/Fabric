package import FabricCore
package import FabricMCP

/// Where the user's answer to a Fabric-side step stands (agent access 4.7), as an operation's record carries it.
package enum StepApproval: Sendable, Hashable {
    /// The step waits for the user's answer until this time on the account's homeserver clock; nothing has been done.
    case waiting(until: ServerInstant)
    /// The user refused it; nothing was done.
    case refused
    /// Nobody answered by this time; nothing was done.
    case timedOut(at: ServerInstant)
    /// The client cancelled it, or a change of its access withdrew it, before it was allowed; nothing was done.
    case withdrawn
}

/// The `approval` object of an operation report (agent access 4.7, 6.3): a fixed code, the time a waiting approval
/// lapses, and Fabric's sentence, so the model can tell the user truthfully that the operation waits for their
/// approval, that they refused it, or that it lapsed with nothing done.
package struct ApprovalReport: ToolOutput, Hashable {
    /// `waiting_for_approval`, `refused_by_user`, `approval_timed_out` or `withdrawn`.
    package let state: OperationCode
    /// When a waiting approval lapses (or lapsed), in milliseconds since 1970 on the homeserver's clock.
    package let expiresAt: Int64?
    /// Fabric's sentence.
    package let message: FabricSentence

    /// The code of a waiting approval.
    package static let waitingCode = "waiting_for_approval"
    /// The code of a refusal.
    package static let refusedCode = "refused_by_user"
    /// The code of an approval nobody gave in time.
    package static let timedOutCode = "approval_timed_out"
    /// The code of a step withdrawn before it was allowed.
    package static let withdrawnCode = "withdrawn"

    /// A report from its parts.
    package init(state: OperationCode, expiresAt: Int64?, message: FabricSentence) {
        self.state = state
        self.expiresAt = expiresAt
        self.message = message
    }

    /// The report of `approval`.
    package init(_ approval: StepApproval) {
        switch approval {
        case .waiting(let until):
            self.init(
                state: OperationCode(Self.waitingCode), expiresAt: until.milliseconds,
                message: FabricSentence(
                    "Waiting for approval: the user must allow this in Fabric, and nothing reaches anyone before they do. If they do not answer by expires_at, nothing happens and the operation ends cancelled."
                ))
        case .refused:
            self.init(state: OperationCode(Self.refusedCode), expiresAt: nil, message: FabricSentence("The user refused this in Fabric. Nothing was done."))
        case .timedOut(let at):
            self.init(
                state: OperationCode(Self.timedOutCode), expiresAt: at.milliseconds,
                message: FabricSentence("The user did not answer in time. Nothing was done."))
        case .withdrawn:
            self.init(
                state: OperationCode(Self.withdrawnCode), expiresAt: nil,
                message: FabricSentence("The request was withdrawn before the user allowed it. Nothing was done."))
        }
    }

    /// The fields.
    package static let shape = ObjectShape(
        ApprovalReport.init(state:expiresAt:message:),
        Field("state", \.state, doc: "waiting_for_approval, refused_by_user, approval_timed_out or withdrawn."),
        Field("expires_at", \.expiresAt, doc: "When a waiting approval lapses, in milliseconds since 1970; nothing happens then."),
        Field("message", \.message, doc: "Fabric's sentence about the approval; tell the user."))
}
