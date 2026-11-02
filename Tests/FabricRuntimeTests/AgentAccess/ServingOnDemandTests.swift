import FabricAccount
import FabricCore
import FabricNotify
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Testing

/// PN-S56's agent-access-on form in process (agent access 2.3, 2.4; CR-W12-52): with background delivery off and agent
/// access on (the default) an agent with a signed-in account is `serving(.onDemand)`, and its runtime, under the plan
/// `ServingStanding` gives and the agent host applies (an empty scope, posting silently), owns no account, sends no
/// request and posts nothing until a client's call demands the account; then it owns that account only, silently.
@Suite(.scratchDirectory)
struct ServingOnDemandTests {
    /// Before demand the account waits `outOfScope` with no request sent and nothing posted; the demand's plan owns the
    /// account, composed silent, and only then does the owner reach the server.
    @Test func servingOnDemandAgentOwnsNothingSyncsNothingAndPostsNothingUntilDemand() async throws {
        // Arrange
        let unit = try await RuntimeUnit.make(role: .agent, suspending: ManualClock(), continuous: ManualClock())
        let account = try await unit.signIn()
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let presence = AgentStanding.presence(of: try await unit.environment.registry.accounts())
        let reading = AgentStanding.unstamped(delivery: .known(.off), access: .known(.on), accounts: presence)
        let standing = ServingStanding(source: ReadStanding(reading: .read(reading)), clock: ManualClock())
        let idlePlan = await standing.apply(.reread)
        let runtime = try unit.processRuntime()
        let recorder = OwnershipRecorder(runtime.coordinator, account: account.key)
        await runtime.apply(OwnershipPlan(scope: .only([]), posting: .silent))
        let running = Task { await runtime.run() }
        let beforeDemand = await recorder.waitFor { state in
            switch state {
            case .observing(.blocked), .acquiring, .owning, .yielding: true
            case .observing: false
            }
        }
        let requestsBeforeDemand = unit.server.started
        let postedBeforeDemand = await unit.presenter.adds

        // Act
        let demanded = await standing.apply(.demand([account.key]))
        if case .changed(.own(let plan)) = demanded {
            await runtime.apply(plan)
        }
        await recorder.waitForOwning()
        await unit.server.waitForRequests(1)
        let posting = await runtime.coordinator.runtime(of: account.key)?.composedPosting
        await runtime.quit(.terminating)
        await running.value

        // Assert
        #expect(reading == .serving(.onDemand))
        #expect(idlePlan == .changed(.idle(.noDemand)))
        #expect(beforeDemand == [.observing(.blocked(.outOfScope))])
        #expect(requestsBeforeDemand == 0)
        #expect(postedBeforeDemand == 0)
        #expect(demanded == .changed(.own(OwnershipPlan(scope: .only([account.key]), posting: .silent))))
        #expect(posting == .silent)
    }
}

/// A standing source answering one reading.
private struct ReadStanding: AgentStandingSource {
    /// The reading.
    let reading: StandingRead

    /// The reading.
    func read() async -> StandingRead {
        reading
    }
}
