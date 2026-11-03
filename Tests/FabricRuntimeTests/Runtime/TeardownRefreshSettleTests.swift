import FabricAPI
@testable import FabricAccount
import FabricCore
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// The teardown's wait for a token refresh (EI 1.10, backbone 3.3, PN 1.3.2) through the production process runtime of
/// the agent on a manual time source: a quit waits at most `AccountRuntime.refreshSettleBound` for a refresh that runs,
/// the owner's replay of a stored `refresh_state = inFlight` (a predecessor killed between its send and its commit)
/// included, and a quit during that replay starts no loop. Each test reads whether the
/// process's run ended once the runtime settled after the quit, so a teardown parked on the bound's deadline shows as
/// not ended, since nothing advances the clock.
@Suite(.scratchDirectory)
struct TeardownRefreshSettleTests {
    /// The store holds `refresh_state = inFlight` from an earlier owner: the lease replays that refresh as its first
    /// request (EI 1.10 step 4), which the silent server never answers, so a quit meanwhile waits for it until the clock
    /// passes the 5 s bound and then aborts it; the run ends then and not before.
    @Test func quitWhileTheOwnersReplayOfAStoredInFlightMarkerRunsWaitsForItUntilTheBound() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn(refresh: .issued(RefreshToken("unit-refresh")))
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
            try CredentialsRecord.markInFlight(in: &txn)
        }
        let run = try await SettlingRun.start(unit, account: account.key, time: time)

        // Act
        await run.agent.quit(.terminating)
        await time.settle()
        let endedBeforeTheBound = run.ended.isSet
        await time.advance(by: AccountRuntime.refreshSettleBound)
        let endedAtTheBound = run.ended.isSet
        await run.finish(after: .zero)

        // Assert
        #expect(!endedBeforeTheBound)
        #expect(endedAtTheBound)
    }

    /// A quit during the owner's replay of a stored `inFlight` refresh (CR-W13-103 (3)): the run starts no loop after the
    /// teardown settled the refresh, so the replayed `POST /refresh` stays the only request the server ever saw (no
    /// `/sync`, no intent's request, no job's read of the server), and the aborted refresh leaves `refresh_state =
    /// inFlight` for the next owner to replay. A run that started its loops once the teardown came first would send at
    /// least the first `/sync` and the key upload the sign-in queued, and would wait for them past the bound.
    @Test func quitDuringTheOwnersReplayStartsNoLoopAndLeavesTheMarkerForTheNextOwner() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn(refresh: .issued(RefreshToken("unit-refresh")))
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in
            try txn.setLifecycle(.initialized)
            try CredentialsRecord.markInFlight(in: &txn)
        }
        let run = try await SettlingRun.start(unit, account: account.key, time: time)
        let requestsAtTheQuit = unit.server.started

        // Act
        await run.agent.quit(.terminating)
        await time.settle()
        await time.advance(by: AccountRuntime.refreshSettleBound)
        let endedAtTheBound = run.ended.isSet
        await run.finish(after: .zero)
        let marker = try await RefreshMarker.read(of: account.key, in: unit)

        // Assert
        #expect(requestsAtTheQuit == 1)
        #expect(endedAtTheBound)
        #expect(unit.server.started == 1)
        #expect(unit.server.syncTraffic.isEmpty)
        #expect(marker == .inFlight)
    }

    /// A refresh whose `POST /refresh` the server holds runs when the agent quits: the teardown waits for it until the
    /// clock passes the 5 s bound, then aborts it, so the run ends with no request of the account left waiting on the
    /// server. (The test's own refresh task is cancelled only after that reading, so a teardown that never aborts it
    /// fails instead of hanging.)
    @Test func quitWhileARefreshRunsWaitsForItUntilTheBoundAndThenAbortsIt() async throws {
        // Arrange
        let time = ManualTimeSource()
        let unit = try await RuntimeUnit.make(role: .agent, time: time.timeSource)
        let account = try await unit.signIn(refresh: .issued(RefreshToken("unit-refresh")))
        try await unit.writeAsOwner(of: account.key) { txn throws(StoreFailure) in try txn.setLifecycle(.initialized) }
        let run = try await SettlingRun.start(unit, account: account.key, time: time)
        let refresher = try await run.refresher()
        let generation = await refresher.generation
        let refreshing = time.activity.root("test.refresh") { await refresher.refresh(after: generation) }
        await time.settle()

        // Act
        await run.agent.quit(.terminating)
        await time.settle()
        let endedBeforeTheBound = run.ended.isSet
        await time.advance(by: AccountRuntime.refreshSettleBound)
        let endedAtTheBound = run.ended.isSet
        let heldAtTheEnd = unit.server.waiting
        refreshing.cancel()
        _ = await refreshing.value
        await run.finish(after: .zero)

        // Assert
        #expect(!endedBeforeTheBound)
        #expect(endedAtTheBound)
        #expect(heldAtTheEnd == 0)
    }
}

/// The agent's process runtime owning one account on a manual time source, and whether its run ended.
private struct SettlingRun {
    /// The agent's process runtime.
    let agent: ProcessRuntime
    /// The account.
    let account: AccountKey
    /// The manual time source.
    let time: ManualTimeSource
    /// Set once the agent's `run()` returned.
    let ended: RunEnded
    /// The agent's run.
    let running: Task<Void, Never>

    /// Runs the unit's agent until it owns `account`, then settles.
    static func start(_ unit: RuntimeUnit, account: AccountKey, time: ManualTimeSource) async throws -> SettlingRun {
        let agent = try unit.processRuntime()
        let states = OwnershipRecorder(agent.coordinator, account: account)
        let ended = RunEnded()
        let running = time.activity.root("test.agent") {
            await agent.run()
            ended.mark()
        }
        await states.waitForOwning()
        await time.settle()
        return SettlingRun(agent: agent, account: account, time: time, ended: ended, running: running)
    }

    /// The owner's token refresher.
    func refresher() async throws -> TokenRefresher {
        guard let runtime = await agent.coordinator.runtime(of: account), case .running(let refresher) = runtime.refresher else {
            throw SettlingRunError.noRefresher
        }
        return refresher
    }

    /// Advances the clock by `bound`, so a teardown still waiting on it ends, and waits for the run's end.
    func finish(after bound: Duration) async {
        await time.advance(by: bound)
        await running.value
    }
}

/// Whether a run ended.
private final class RunEnded: Sendable {
    /// Whether it ended.
    private let state = Mutex(RunEnding.running)

    /// Records the end.
    func mark() {
        state.withLock { $0 = .ended }
    }

    /// Whether the run ended.
    var isSet: Bool {
        state.withLock { $0 } == .ended
    }
}

/// Where a run stands.
private enum RunEnding: Sendable, Equatable {
    /// Still running.
    case running
    /// Its `run()` returned.
    case ended
}

/// The store's `refresh_state`, read as an owner once the run ended.
private final class RefreshMarker: Sendable {
    /// The state read.
    private let state = Mutex<RefreshState?>(nil)

    /// `account`'s stored `refresh_state`; `nil` when the store holds no credentials.
    static func read(of account: AccountKey, in unit: RuntimeUnit) async throws -> RefreshState? {
        let marker = RefreshMarker()
        try await unit.writeAsOwner(of: account) { txn throws(StoreFailure) in
            if case .found(let credentials) = try CredentialsRecord.read(in: txn) {
                marker.state.withLock { $0 = credentials.refreshState }
            }
        }
        return marker.state.withLock { $0 }
    }
}

/// Why a run's part could not be read.
private enum SettlingRunError: Error {
    /// The owner runs no token refresher.
    case noRefresher
}
