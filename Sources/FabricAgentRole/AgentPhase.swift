package import FabricRuntime

/// Phases of the headless role (PN 1.2.4; logged at notice and written to `agent_status.phase`).
///
/// A dormant or stopping agent owns no account and neither syncs nor posts, and registration verification accepts only
/// `running` and the serving phases (PN 1.2.3 step 6, agent access 2.3), so a dormant agent is never reported as live.
/// A serving agent stays registered for agent access while delivery is off or no account exists: it posts nothing for
/// the ledger and owns an account only while agent work demands it. There is no `responderOnly` phase:
/// a dormant agent still handles notification responses through its delegate, which writes only to inboxes.
package enum AgentPhase: Sendable, Equatable {
    /// Process started; taking `agent.lock`.
    case launching
    /// Background delivery is not wanted, or this bundle copy is not the registered one: no account is owned, nothing
    /// syncs or posts.
    case dormant(DormantReason)
    /// Singleton: `agent.sqlite` open, status written, accounts loaded.
    case running
    /// Serving agent access without delivering notifications (agent access 2.3): with no ownable account, or on
    /// demand with background delivery off.
    case serving(ServingMode)
    /// `SIGTERM` received (or an update found on disk): stopping owner components, then exit.
    case stopping

    /// The phase as `agent_status.phase` stores it, the dormant reason folded in.
    package var code: AgentPhaseCode {
        switch self {
        case .launching: .launching
        case .dormant(.userTurnedOff): .dormantUserTurnedOff
        case .dormant(.noAccounts): .dormantNoAccounts
        case .dormant(.notTheRegisteredCopy): .dormantNotTheRegisteredCopy
        case .running: .running
        case .serving(.noAccounts): .servingNoAccounts
        case .serving(.onDemand): .servingOnDemand
        case .stopping: .stopping
        }
    }

    /// The phase's name in logs.
    package var name: String {
        switch self {
        case .launching: "launching"
        case .dormant(.userTurnedOff): "dormant(userTurnedOff)"
        case .dormant(.noAccounts): "dormant(noAccounts)"
        case .dormant(.notTheRegisteredCopy): "dormant(notTheRegisteredCopy)"
        case .running: "running"
        case .serving(.noAccounts): "serving(noAccounts)"
        case .serving(.onDemand): "serving(onDemand)"
        case .stopping: "stopping"
        }
    }
}

/// Why the headless role stays dormant (PN 1.2.4). The runtime's startup machine declares the type as
/// `AgentDormancy`; this is PN's name for it, path-only and without `responderOnly`.
package typealias DormantReason = AgentDormancy
