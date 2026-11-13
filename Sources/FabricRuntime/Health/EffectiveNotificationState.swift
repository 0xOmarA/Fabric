package import FabricNotify

/// What the user should understand about one account's notifications (PN 1.10.1): shown in Settings and named by
/// the quit sheet (PN 1.10.4).
///
/// A user choice that switches notifications off is a state (`off`), never a problem; a problem that stops them
/// in every process is `degraded`; a problem that stops them only while Fabric is closed (the agent cannot
/// deliver) is `onlyWhileOpen`.
///
/// ```swift
/// let state = EffectiveNotificationState(inputs: inputs)
/// if state.isWorseAfterQuit { showQuitSheet(for: account) }
/// ```
package enum EffectiveNotificationState: Sendable, Equatable {
    /// Notifications arrive while Fabric is open and while it is closed.
    case on
    /// They arrive only while Fabric is open, for this reason.
    case onlyWhileOpen(DeliveryProblem)
    /// The user turned them off.
    case off(OffReason)
    /// They may not arrive at all.
    case degraded(DeliveryProblem)
}

extension EffectiveNotificationState {
    /// The state of one account from its inputs, in PN 1.10.1's order: a user's choice first (an account whose
    /// notifications are off has no delivery problem worth showing), then a problem of the account or of the
    /// shared permission, then background delivery, then the agent's availability.
    package init(inputs: NotificationStateInputs) {
        switch (inputs.masterRule, inputs.deviceDelivery) {
        case (.enabled, _):
            self = .off(.masterRule)
            return
        case (.disabled, .off):
            self = .off(.deviceDeliveryOff)
            return
        case (.disabled, .on):
            break
        }
        if case .degraded(let problem) = inputs.accountHealth, problem.scope != .agent {
            self = .degraded(problem)
            return
        }
        switch (inputs.background, inputs.agent) {
        case (.off, _):
            self = .off(.backgroundDeliveryOff)
        case (.on, .unavailable(let problem)):
            self = .onlyWhileOpen(problem)
        case (.on, .available):
            self = .on
        }
    }

    /// Whether quitting the app stops notifications the account gets while the app is open, which the quit sheet
    /// names before the app quits (PN 1.10.4): only `onlyWhileOpen`. An account turned off by the user, and one whose
    /// notifications do not arrive even while the app is open (`degraded`), lose nothing by quitting.
    package var isWorseAfterQuit: Bool {
        switch self {
        case .on, .off, .degraded: false
        case .onlyWhileOpen: true
        }
    }
}

/// User choices that switch notifications off (states, not problems; PN 1.10.1).
package enum OffReason: Sendable, Equatable {
    /// `.m.rule.master` is enabled (possibly by another client, N15).
    case masterRule
    /// "Notifications on this Mac" is off.
    case deviceDeliveryOff
    /// Background delivery is off (agent unregistered by choice).
    case backgroundDeliveryOff
}

/// The app's view of whether the agent can deliver while the app is closed (PN 1.10.1), computed from the
/// registration state, `agent.sqlite` and the running-process probe. The permission is shared by both roles, so
/// it is not part of this.
package enum AgentAvailability: Sendable, Equatable {
    /// Registered and running this build.
    case available
    /// Not available; the problem is one of the agent-scope cases of `DeliveryProblem`.
    case unavailable(DeliveryProblem)
}

/// Whether background delivery should exist at all (PN 1.2.3; stored by the registrar in `registry.sqlite`,
/// never in `ui.sqlite`, so a damaged UI database can never turn background syncing back on).
package enum BackgroundDeliveryPreference: Int64, Sendable, Equatable {
    /// Register the agent after the first initialised account.
    case on = 1
    /// The user turned background delivery off; keep the agent unregistered.
    case off = 2
}

/// Whether the account's `.m.rule.master` push rule is enabled (PN 1.12).
package enum MasterRuleSwitch: Sendable, Equatable {
    /// Enabled: every notification is off on every device.
    case enabled
    /// Disabled.
    case disabled
}

/// What `EffectiveNotificationState` is computed from.
package struct NotificationStateInputs: Sendable, Equatable {
    /// The account's master rule.
    package let masterRule: MasterRuleSwitch
    /// "Notifications on this Mac" (`notify_prefs.device_delivery`).
    package let deviceDelivery: DeviceDelivery
    /// The account's delivery health in this process.
    package let accountHealth: DeliveryHealth
    /// The background-delivery preference.
    package let background: BackgroundDeliveryPreference
    /// Whether the agent can deliver while the app is closed.
    package let agent: AgentAvailability

    /// Inputs from their parts.
    package init(
        masterRule: MasterRuleSwitch, deviceDelivery: DeviceDelivery, accountHealth: DeliveryHealth, background: BackgroundDeliveryPreference,
        agent: AgentAvailability
    ) {
        self.masterRule = masterRule
        self.deviceDelivery = deviceDelivery
        self.accountHealth = accountHealth
        self.background = background
        self.agent = agent
    }
}
