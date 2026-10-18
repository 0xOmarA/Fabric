package import FabricAccount

/// Whether the headless role should run (PN 1.2.4), decided from the preference, the account set and the registration
/// stamp; pure, so the agent and the registrar's tests share one rule.
///
/// The stamp is compared first and by path only: an agent whose bundle path is not the stamp's is
/// `dormant(.notTheRegisteredCopy)` whatever the preference says, because the job's label is shared by every copy of
/// the channel and only the registered copy's app may replace or remove the job (PN 1.2.3 step 4). The build is never
/// compared: an in-place update keeps the path, and an agent of an older build is `agentOutdated` (PN 1.4), never
/// dormant. Only then does "not wanted" apply: the preference `off` (or a code this build does not know) is
/// `userTurnedOff`, no ownable account is `noAccounts`; in those two cases the agent unregisters its own job.
///
/// | Stamp | Preference | Accounts | Standing |
/// |-------|------------|----------|----------|
/// | absent or another path | any | any | `dormant(.notTheRegisteredCopy)` |
/// | own path | `off` or unknown | any | `dormant(.userTurnedOff)` |
/// | own path | `on` | none | `dormant(.noAccounts)` |
/// | own path | `on` | some | `wanted` |
///
/// ```swift
/// switch AgentStanding.evaluate(preference: preference, accounts: presence, stamp: stamp, own: BundlePath(bundle)) {
/// case .wanted: run()
/// case .dormant(let reason): idle(reason)
/// }
/// ```
package enum AgentStanding {
    /// The standing of an agent running from `own`.
    package static func evaluate(preference: PreferenceReading, accounts: AccountPresence, stamp: StampReading, own: BundlePath) -> WantedOutcome {
        guard case .present(let registered) = stamp, registered.path == own else {
            return .dormant(.notTheRegisteredCopy)
        }
        guard case .known(.on) = preference else {
            return .dormant(.userTurnedOff)
        }
        switch accounts {
        case .none: return .dormant(.noAccounts)
        case .some: return .wanted
        }
    }

    /// Whether a dormancy means background delivery is not wanted, the only dormancy in which the agent unregisters its
    /// own job (PN 1.2.4); an agent that is not the registered copy idles and never unregisters.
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
    /// Read: wanted, or dormant for a reason.
    case read(WantedOutcome)
    /// `registry.sqlite` could not be read; the agent owns nothing and changes nothing until a later read succeeds.
    case unreadable
}

/// Reads the standing of the agent running from one bundle path (PN 1.2.4): at launch and on `accountsChanged` or
/// `agentStatusChanged`.
///
/// ```swift
/// let source = AgentStandingReader(preferences: preferences, registry: registry, own: BundlePath(Bundle.main.bundleURL))
/// if case .read(.wanted) = await source.read() { startOwning() }
/// ```
package struct AgentStandingReader: Sendable {
    /// The preference and the stamp.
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
            let preference = try await preferences.backgroundDelivery()
            let stamp = try await preferences.stamp()
            let accounts = try await registry.accounts()
            return .read(AgentStanding.evaluate(preference: preference, accounts: AgentStanding.presence(of: accounts), stamp: stamp, own: own))
        } catch {
            return .unreadable
        }
    }
}
