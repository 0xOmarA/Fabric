internal import FabricAccount
package import FabricCore
internal import FabricSync
package import FabricWork

/// The command kinds agent access's production composition registers (agent access 6.3, CR-W12-50): DC's room kinds
/// (`RoomKindRegistrations`, `sync.fillHistory` among them), the display-name profile edit and `work.withdrawCommand`.
/// Every process that reads an agent operation's status builds its table from here, so the app, the agent and the agent
/// host's `agentOperations` probe read the same kinds; W12.7f's fixture kinds join it in the fixture host only.
package enum AgentAccessKinds {
    /// The registrations.
    package static var registrations: [KindRegistration] {
        RoomKindRegistrations.all + [
            KindRegistration(AccountOperationCommand<ProfileEditOperation>.self, intentKinds: [ProfileEditOperation.kindID]),
            KindRegistration(WithdrawCommand.self, intentKinds: []),
        ]
    }

    /// The table of `registrations`.
    package static func table() throws(KindRegistrationError) -> RegisteredKinds {
        try RegisteredKinds(registrations)
    }
}

/// No client rows yet (agent access's verified client rows are W12.7d's): every client reads as unknown.
package struct NoAgentClients: AgentClientDirectory {
    /// Nothing.
    package init() {}

    /// Unknown.
    package func display(of client: ClientKey) async -> ClientDisplay {
        .unknownClient
    }
}

/// No grant store yet (agent access's grants are W12.7d's): no grant covers any operation, so a sheet refuses an
/// answer rather than trusting one that cannot be checked.
package struct NoAgentGrantCoverage: AgentGrantCoverage {
    /// Nothing.
    package init() {}

    /// Changed.
    package func coverage(of client: ClientKey, account: AccountKey) async -> GrantCoverage {
        .changed
    }
}
