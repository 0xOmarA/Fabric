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
    /// Registered; waiting for a live agent of this build: up to 30 s of awake time after a registration this pass made,
    /// 10 s for an item found registered (`VerificationTiming`). The window and the quit question never call it "not
    /// running": a start that is merely slow reads as starting.
    case verifying(attempt: RegistrationAttempt)
    /// Registered in place of another build's item (an update, or an older or newer copy kept elsewhere, PN 1.2.3 step
    /// 4); waiting, as `verifying(.first)` does, for a live agent of this build. The window says "Fabric is updating its
    /// background item." (`agentOutdated`, PN 1.4) until the agent is live, or says that it is not running once the wait
    /// ends without it (`notRunning(.noLiveAgent)`).
    case updating
    /// A live agent of this build runs from this bundle.
    case running(AgentInstance)
    /// A live agent of this build serves agent access without delivering notifications (agent access 2.3): no account
    /// exists, or background delivery is off.
    case serving(AgentInstance, ServingReason)
    /// The user must enable the item in System Settings (`.requiresApproval`).
    case needsApproval
    /// Registered but no live agent of this build within the bound: after a registration this pass made, or after one
    /// more unregister-register pair for an item found registered without a live agent.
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
        case .updating: .unavailable(.agentOutdated)
        }
    }

    /// The state's name in logs.
    var name: String {
        switch self {
        case .notWanted(.noAccounts): "notWanted(noAccounts)"
        case .notWanted(.userTurnedOff): "notWanted(userTurnedOff)"
        case .registering: "registering"
        case .updating: "updating"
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
    /// The first look: after this pass's own `register()`, or at an item found registered.
    case first = 1
    /// After one more unregister-register pair, for an item found registered with no live agent.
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
///
/// After a registration the registrar made itself it waits `afterRegistration`, 30 s of awake time: launchd starts a
/// newly loaded job when it gets to it, about 10 s late on a loaded Mac (row F2's sightings, 2026-11-13); a job whose
/// agent ended less than 10 s before is held by launchd's throttle for 10 s (F-PN28: 10.15 to 10.28 s), as after an
/// unregister-register pair or an in-place update; and the agent then reaches `running` in about half a second, a few
/// seconds while its stores open on a loaded Mac. 30 s covers a late start and one throttled restart with room to spare.
/// An item found registered, whose agent launchd started long before, is looked for `bound`, 10 s.
package struct VerificationTiming: Sendable, Equatable {
    /// The production timing: 10 s for an item found registered, 30 s after a registration, read every 250 ms.
    package static let production = VerificationTiming(bound: .seconds(10), afterRegistration: .seconds(30), poll: .milliseconds(250))

    /// Awake time the registrar looks for a live agent of an item it found registered.
    package let bound: Duration
    /// Awake time the registrar waits for the agent of a registration it made itself.
    package let afterRegistration: Duration
    /// Awake time between two reads of `agent.sqlite`.
    package let poll: Duration

    /// A timing from its parts.
    package init(bound: Duration, afterRegistration: Duration, poll: Duration) {
        self.bound = bound
        self.afterRegistration = afterRegistration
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
