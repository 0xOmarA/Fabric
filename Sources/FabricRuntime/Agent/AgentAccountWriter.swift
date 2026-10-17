/// Writes each account's ownership and health to `agent.sqlite` as they change (PN 1.10.2), so the app can show them;
/// nothing reads them as current without the status row's live pid. An ownership change is written with the health
/// the board shows then, and a health change with the ownership the coordinator holds then, so each write carries
/// both columns as they stand. `AccountReports` feeds it from before `ProcessRuntime.run()` starts any account.
struct AgentAccountWriter: AccountReportSink {
    /// `agent.sqlite`.
    let store: AgentStatusStore
    /// The coordinator, for the ownership of a health change.
    let coordinator: OwnershipCoordinator
    /// The board, for the health of an ownership change.
    let board: HealthBoard

    /// Writes the change with the account's health now; a failed write is left to the next change.
    func ownershipChanged(_ change: OwnershipChange) async {
        let health = await board.health(of: change.account)
        try? await store.writeAccount(change.account, ownership: change.state.code, problem: Self.report(of: health))
    }

    /// Writes the health with the account's ownership now; a failed write is left to the next change.
    func healthChanged(_ snapshot: HealthSnapshot) async {
        let state = await coordinator.state(of: snapshot.account)
        try? await store.writeAccount(snapshot.account, ownership: state.code, problem: Self.report(of: snapshot.health))
    }

    /// A health value as `agent_account` stores it.
    private static func report(of health: DeliveryHealth) -> SourceReport {
        switch health {
        case .healthy, .catchingUp: .clear
        case .degraded(let problem): .problem(problem)
        }
    }
}
