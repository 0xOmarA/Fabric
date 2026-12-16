internal import FabricAccount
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
