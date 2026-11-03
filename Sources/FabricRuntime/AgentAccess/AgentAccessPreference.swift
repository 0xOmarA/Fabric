/// Whether this Mac serves agent access (agent access 2.3, owner decision 17): the always-on MCP server's switch, a
/// device preference beside `BackgroundDeliveryPreference` in `registry.sqlite`'s `device_preference` module. Only the
/// app writes it, and each write posts `agentStatusChanged`, so a running agent re-reads its standing.
///
/// Default on (no row is `on`): nothing is reachable before the user approves a client (agent access 4.4), and with
/// background delivery off the agent then serves on demand instead of unregistering (`serving(.onDemand)`).
package enum AgentAccessPreference: Int64, Sendable, Equatable, CaseIterable {
    /// Serve agent access: the agent stays registered and listens even with delivery off or no account.
    case on = 1
    /// Do not serve: standing follows background delivery alone, as before agent access.
    case off = 2
}

/// The agent access preference as read; a later build may write a code this build does not know.
package enum AgentAccessReading: Sendable, Equatable {
    /// A preference this build knows (the default `on` when no row exists).
    case known(AgentAccessPreference)
    /// A code a newer build wrote. Standing treats it as `off`, so an unknown choice never makes the agent serve.
    case unrecognized(Int64)

    /// Whether the reading serves agent access.
    package var serves: Bool {
        switch self {
        case .known(.on): true
        case .known(.off), .unrecognized: false
        }
    }
}
