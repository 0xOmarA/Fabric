package import FabricAccount

/// How a serving agent serves (agent access 2.3): the two standings in which agent access keeps the agent registered
/// although background delivery is not wanted.
package enum ServingMode: Sendable, Hashable {
    /// No ownable account exists: the listener is up and nothing is owned (`list_accounts` answers `[]`).
    case noAccounts
    /// Background delivery is off and accounts exist: an episode owns the accounts agent work demands, silently.
    case onDemand
}

/// Why the headless role stays dormant (PN 1.2.4 `DormantReason`, without `responderOnly`).
package enum AgentDormancy: Sendable, Equatable {
    /// Background delivery is off.
    case userTurnedOff
    /// No initialised account exists.
    case noAccounts
    /// The registration stamp is absent or names another bundle path; the build is never compared.
    case notTheRegisteredCopy
}

/// Whether the agent should run, and how (PN 1.2.4, agent access 2.3).
package enum WantedOutcome: Sendable, Equatable {
    /// Background delivery is wanted and this is the registered copy.
    case wanted
    /// Delivery is not wanted (or no account exists), but agent access is on: the agent stays registered and serves.
    case serving(ServingMode)
    /// Dormant for this reason.
    case dormant(AgentDormancy)
}

/// Whether the headless role should run, and how (PN 1.2.4, agent access 2.3), decided from the two preferences, the
/// account set and the registration stamp; pure, so the agent, the registrar and `ServingStanding` share one rule.
///
/// The stamp is compared first and by path only: an agent whose bundle path is not the stamp's is
/// `dormant(.notTheRegisteredCopy)` whatever the preferences say, because the job's label is shared by every copy of
/// the channel and only the registered copy's app may replace or remove the job (PN 1.2.3 step 4). The build is never
/// compared: an in-place update keeps the path, and an agent of an older build is `agentOutdated` (PN 1.4), never
/// dormant. Then background delivery with an ownable account is `wanted`; otherwise agent access on keeps the agent
/// registered as `serving`, and only with both preferences saying not wanted is it dormant and unregisters its own job.
/// A preference code this build does not know reads as `off`, so an unknown choice never makes the agent sync or serve.
///
/// | Stamp | Delivery | Agent access | Accounts | Standing |
/// |-------|----------|--------------|----------|----------|
/// | absent or another path | any | any | any | `dormant(.notTheRegisteredCopy)` |
/// | own path | `on` | any | some | `wanted` |
/// | own path | any | `on` | none | `serving(.noAccounts)` |
/// | own path | `off` or unknown | `on` | some | `serving(.onDemand)` |
/// | own path | `off` or unknown | `off` or unknown | any | `dormant(.userTurnedOff)` |
/// | own path | `on` | `off` or unknown | none | `dormant(.noAccounts)` |
///
/// ```swift
/// switch AgentStanding.evaluate(delivery: delivery, access: access, accounts: presence, stamp: stamp, own: BundlePath(bundle)) {
/// case .wanted: run()
/// case .serving(let mode): serve(mode)
/// case .dormant(let reason): idle(reason)
/// }
/// ```
package enum AgentStanding {
    /// The standing of an agent running from `own`.
    package static func evaluate(
        delivery: PreferenceReading, access: AgentAccessReading, accounts: AccountPresence, stamp: StampReading, own: BundlePath
    ) -> WantedOutcome {
        guard case .present(let registered) = stamp, registered.path == own else {
            return .dormant(.notTheRegisteredCopy)
        }
        return unstamped(delivery: delivery, access: access, accounts: accounts)
    }

    /// The standing without the stamp's column: the agent host, which has no bundle and no launchd job, and the stamp's
    /// own-path rows of the table above.
    package static func unstamped(delivery: PreferenceReading, access: AgentAccessReading, accounts: AccountPresence) -> WantedOutcome {
        let delivers = delivery == .known(.on)
        switch (delivers, access.serves, accounts) {
        case (true, _, .some): return .wanted
        case (_, true, .none): return .serving(.noAccounts)
        case (false, true, .some): return .serving(.onDemand)
        case (false, false, _): return .dormant(.userTurnedOff)
        case (true, false, .none): return .dormant(.noAccounts)
        }
    }

    /// Whether a dormancy means neither background delivery nor agent access is wanted, the only dormancy in which the
    /// agent unregisters its own job (PN 1.2.4, agent access 2.3); an agent that is not the registered copy idles and
    /// never unregisters, and a serving agent is not dormant at all.
    package static func unregisters(_ dormancy: AgentDormancy) -> SelfUnregistration {
        switch dormancy {
        case .userTurnedOff, .noAccounts: .unregister
        case .notTheRegisteredCopy: .idle
        }
    }

    /// Whether `accounts` holds an account the agent could own: `active` or `softLoggedOut` with an access this build
    /// knows (backbone 2.6, EI 1.8, 1.36); a guest needs the agent like anyone (PN 1.3.7).
    package static func presence(of accounts: [RegisteredAccount]) -> AccountPresence {
        let ownable = accounts.contains { row in
            switch (row.stage, row.access) {
            case (.active, .member), (.active, .guest), (.softLoggedOut, .member), (.softLoggedOut, .guest): true
            case (.creating, _), (.retired, _), (.loggingOut, _), (.unknown, _), (_, .unknown): false
            }
        }
        return ownable ? .some : .none
    }
}

/// What a dormant agent does about its own job.
package enum SelfUnregistration: Sendable, Equatable {
    /// Background delivery is not wanted: unregister the job (launchd ends the process, F-PN24).
    case unregister
    /// Another copy is registered: idle and never touch the job.
    case idle
}

/// The agent's standing as read from the stores, or why it could not be read.
package enum StandingRead: Sendable, Equatable {
    /// Read: wanted, serving, or dormant for a reason.
    case read(WantedOutcome)
    /// `registry.sqlite` could not be read; the agent owns nothing and changes nothing until a later read succeeds.
    case unreadable
}

/// Reads the standing of the agent running from one bundle path (PN 1.2.4, agent access 2.3): at launch and on
/// `accountsChanged` or `agentStatusChanged`.
///
/// ```swift
/// let source = AgentStandingReader(preferences: preferences, registry: registry, own: BundlePath(Bundle.main.bundleURL))
/// if case .read(.wanted) = await source.read() { startOwning() }
/// ```
package struct AgentStandingReader: Sendable {
    /// The preferences and the stamp.
    private let preferences: DevicePreferences
    /// The account rows.
    private let registry: AccountRegistry
    /// This process's bundle path.
    private let own: BundlePath

    /// A reader for the agent running from `own`.
    package init(preferences: DevicePreferences, registry: AccountRegistry, own: BundlePath) {
        self.preferences = preferences
        self.registry = registry
        self.own = own
    }

    /// The standing now.
    package func read() async -> StandingRead {
        do {
            let delivery = try await preferences.backgroundDelivery()
            let access = try await preferences.agentAccess()
            let stamp = try await preferences.stamp()
            let accounts = try await registry.accounts()
            return .read(
                AgentStanding.evaluate(delivery: delivery, access: access, accounts: AgentStanding.presence(of: accounts), stamp: stamp, own: own))
        } catch {
            return .unreadable
        }
    }
}
