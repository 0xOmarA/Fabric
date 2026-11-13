package import FabricAccount
package import FabricNotify
package import FabricStore

/// The app's view of the agent registration (PN 1.2.3; published by `AgentRegistrar`, logged at notice).
package enum RegistrationState: Sendable, Equatable {
    /// Neither preference wants the agent (background delivery off or no account, and agent access off); the agent is
    /// unregistered.
    case notWanted(NotWantedReason)
    /// `register()` or the unregister-register pair is in progress.
    case registering
    /// Registered; waiting up to 10 s of awake time for a live agent of this build.
    case verifying(attempt: RegistrationAttempt)
    /// A live agent of this build runs from this bundle.
    case running(AgentInstance)
    /// A live agent of this build serves agent access without delivering notifications (agent access 2.3): no account
    /// exists, or background delivery is off.
    case serving(AgentInstance, ServingReason)
    /// The user must enable the item in System Settings (`.requiresApproval`).
    case needsApproval
    /// Registered but no live agent of this build after two attempts.
    case notRunning(RegistrationFailure)

    /// What the settings form and `EffectiveNotificationState` show for this state (PN 1.10.1): the agent is available
    /// only while running; a state on its way there is not yet a problem. A serving agent delivers no notifications and
    /// serves only when delivery is off or no account exists, so notifications read it exactly as `notWanted` (agent
    /// access 2.3); the Agents pane reads the `serving` case itself.
    package var availability: AgentAvailability {
        switch self {
        case .running: .available
        case .needsApproval: .unavailable(.loginItemNeedsApproval)
        case .notRunning(let failure): .unavailable(.agentNotRunning(failure))
        case .notWanted, .serving, .registering, .verifying: .unavailable(.agentNotRunning(.noLiveAgent))
        }
    }

    /// The state's name in logs.
    var name: String {
        switch self {
        case .notWanted(.noAccounts): "notWanted(noAccounts)"
        case .notWanted(.userTurnedOff): "notWanted(userTurnedOff)"
        case .registering: "registering"
        case .verifying(.first): "verifying(first)"
        case .verifying(.second): "verifying(second)"
        case .running: "running"
        case .serving(_, .noAccounts): "serving(noAccounts)"
        case .serving(_, .deliveryOff): "serving(deliveryOff)"
        case .needsApproval: "needsApproval"
        case .notRunning(.noLiveAgent): "notRunning(noLiveAgent)"
        case .notRunning(.registerFailed): "notRunning(registerFailed)"
        }
    }
}

/// Why registration is not wanted (agent access off in both cases).
package enum NotWantedReason: Sendable, Equatable {
    /// No account store is initialised.
    case noAccounts
    /// `BackgroundDeliveryPreference.off`.
    case userTurnedOff
}

/// Why a registered agent serves agent access without delivering notifications (agent access 2.3).
package enum ServingReason: Sendable, Equatable {
    /// No account store is initialised (`serving(.noAccounts)`).
    case noAccounts
    /// Background delivery is off (`serving(.onDemand)`).
    case deliveryOff
}

/// Which verification attempt is running.
package enum RegistrationAttempt: Int, Sendable, Equatable {
    /// After the first `register()` or re-registration.
    case first = 1
    /// After one more unregister-register pair.
    case second = 2
}

/// A verified agent process.
package struct AgentInstance: Sendable, Equatable {
    /// Its pid (from `agent.sqlite`, confirmed by the process probe).
    package let pid: Int32
    /// Its build ID, equal to the app's.
    package let build: BuildStamp

    /// An instance from its parts.
    package init(pid: Int32, build: BuildStamp) {
        self.pid = pid
        self.build = build
    }
}

/// How long and how often the registrar looks for a live agent (PN 1.2.3 step 6).
package struct VerificationTiming: Sendable, Equatable {
    /// The production timing: 10 s of awake time, read every 250 ms.
    package static let production = VerificationTiming(bound: .seconds(10), poll: .milliseconds(250))

    /// Awake time an attempt waits for a live agent.
    package let bound: Duration
    /// Awake time between two reads of `agent.sqlite`.
    package let poll: Duration

    /// A timing from its parts.
    package init(bound: Duration, poll: Duration) {
        self.bound = bound
        self.poll = poll
    }
}

/// The account set as the registrar needs it.
package protocol RegistrarAccounts: Sendable {
    /// Whether any account this Mac could deliver for exists.
    func presence() async throws(RegistryFailure) -> AccountPresence
}

/// The registry is the account set: `active` and `softLoggedOut` rows count.
extension AccountRegistry: RegistrarAccounts {
    /// Whether any row is `active` or `softLoggedOut`.
    package func presence() async throws(RegistryFailure) -> AccountPresence {
        AgentStanding.presence(of: try await accounts())
    }
}

/// Why the registrar could not reconcile: a store it reads failed (the app shows its storage banner), or the pass was
/// cancelled.
package enum RegistrarFailure: Error, Sendable, Equatable {
    /// `registry.sqlite` (preference, stamp) or `agent.sqlite` failed.
    case store(StoreFailure)
    /// The account rows could not be read.
    case registry(RegistryFailure)
    /// The calling task was cancelled (the app quits) before the pass reached a finding: nothing more was registered or
    /// removed, no state was published for it, and the item stays as the pass left it. A cancelled pass is never read as
    /// "no live agent".
    case cancelled
}
