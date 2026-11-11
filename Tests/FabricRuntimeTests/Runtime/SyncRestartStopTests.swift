import FabricAPI
import FabricAccount
import FabricCore
import FabricRuntime
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import Synchronization
import Testing

/// A lease end that comes while the sync loop's supervisor waits out a restart backoff ends the lease at once (backbone
/// 6.4, 3.3; DC 6.3 step 5; CR-W13-176). The sync loop stops on the lease's `SyncStopSwitch`, not by cancellation, so its
/// supervisor waits between two runs on that stop: a yield or a quit requested before or during the wait ends the
/// supervision with no further run, where the wait used to last the whole backoff (a guest's owner retired by its upgrade
/// onto another device held the guest store's lock, against the new device's salvage and the app's quit, until the clock
/// passed the backoff). Every clock is one `ManualTimeSource` that no step of a case moves; the backoff jitter is fixed.
@Suite(.scratchDirectory)
struct SyncRestartStopTests {
    /// The first restart backoff of the `mustSucceed` profile with the jitter fixed at 1 (backbone 4.6: 1 s × 2¹).
    static let firstBackoff = RetryPolicy.backoff(profile: .mustSucceed, attempt: .first, jitter: .none)

    /// The production app runtime owns an account whose every `/sync` fails as one with no credentials to attach
    /// (`notSignedIn`: the registry retired the account or ended its session, EI 1.10), so the sync loop exits
    /// `sessionEnded`, which the health board shows, and its supervisor waits out its first backoff. The lease then ends
    /// (the process quits, or the registry retires the account and the process yields it): once the process came to
    /// rest, with no clock moved, the account is observing, its store's lock is free and no `/sync` was sent after the
    /// end was requested.
    @Test(arguments: LeaseEnd.allCases)
    func aLeaseEndWhileTheSyncLoopWaitsOutItsRestartBackoffEndsTheLeaseAtOnce(_ end: LeaseEnd) async throws {
        // Arrange
        let rig = try await SignedOutRig.start()
        await rig.rest()
        let shownBefore = await rig.unit.environment.board.report(of: .session, account: rig.account)
        let syncsBefore = rig.server.syncRequests

        // Act
        try await end.request(on: rig)
        await rig.rest()
        let state = await rig.runtime.coordinator.state(of: rig.account)
        let lockFree = try await rig.unit.lockIsFree(rig.account)
        let syncsAfter = rig.server.syncRequests
        await rig.quit()

        // Assert
        #expect(shownBefore == .problem(.sessionEnded))
        #expect(syncsBefore >= 1)
        #expect(state == end.endState, "at rest after the \(end) with no clock moved: \(state)")
        #expect(lockFree)
        #expect(syncsAfter == syncsBefore)
    }

    /// The stop comes first: a run requests the lease's stop and then exits `sessionEnded` (a yield arrived while its
    /// request failed). The supervisor reports the problem and ends at once, without waiting out the backoff on a clock
    /// that does not move and without a second run.
    @Test func aStopRequestedBeforeARunExitsEndsTheSupervisionWithoutABackoff() async throws {
        // Arrange
        let time = ManualTimeSource()
        let board = HealthBoard()
        let account = try AccountKey("0123456789abcdef0123456789abcdef")
        let stop = SyncStopSwitch()
        let runs = LoopRuns()
        let supervisor = LoopSupervisor(account: account, board: board, time: time.timeSource, jitter: .none)
        let ended = EventLatch()

        // Act
        let running = time.activity.root("test.supervision") {
            try? await supervisor.supervise(stop: stop) { _ in StoppingLoop(stop: stop, runs: runs) }
            ended.open()
        }
        await time.settle()
        let endedAtOnce = ended.isOpen
        if !endedAtOnce {
            running.cancel()
        }
        await running.value
        let shown = await board.report(of: .session, account: account)

        // Assert
        #expect(endedAtOnce)
        #expect(runs.value == 1)
        #expect(shown == .problem(.sessionEnded))
    }
}

/// How a case ends the lease.
enum LeaseEnd: String, CaseIterable, Sendable, CustomStringConvertible {
    /// The process quits (`terminating`).
    case quit
    /// The registry retires the account (a revoked device, as an upgrade onto another device retires the guest), and
    /// the process yields it (`retired`).
    case retirement

    /// Requests the end on `rig`.
    func request(on rig: SignedOutRig) async throws {
        switch self {
        case .quit:
            await rig.runtime.quit(.terminating)
        case .retirement:
            guard let row = try await rig.unit.registry.accounts().first(where: { $0.key == rig.account }) else {
                throw SignedOutRigMisuse.noRow
            }
            _ = try await rig.unit.registry.transition(rig.account, from: row.sequence, to: .retired(.deviceRevoked(.hardLogout)))
        }
    }

    /// The account's state once the lease ended.
    var endState: OwnershipState {
        switch self {
        case .quit: .observing(.lowerPriority)
        case .retirement: .observing(.blocked(.stageNotOwnable))
        }
    }

    /// The case's name.
    var description: String {
        rawValue
    }
}

/// The production app runtime over a `RuntimeUnit` with one signed-in account, whose every `/sync` fails `notSignedIn`.
struct SignedOutRig {
    /// The external waits only something outside the process ends: the homeserver's requests, which never answer.
    static let outsideWaits: Set<String> = ["silentHomeserver.request"]

    /// Every clock of the process.
    let time: ManualTimeSource
    /// The unit.
    let unit: RuntimeUnit
    /// The server its requests go to.
    let server: SignedOutSync
    /// The account.
    let account: AccountKey
    /// The runtime.
    let runtime: ProcessRuntime
    /// The runtime's run.
    let running: Task<Void, Never>

    /// Signs an account in and launches the app's process runtime.
    static func start() async throws -> SignedOutRig {
        let time = ManualTimeSource()
        let server = SignedOutSync(server: SilentHomeserver(role: .app, facts: .silent, upgrade: .silent, time: time.timeSource))
        let unit = try await RuntimeUnit.make(time: time.timeSource, sender: server, syncJitter: .none)
        let registered = try await unit.signIn()
        let runtime = try unit.processRuntime()
        let running = time.activity.root("test.runtime") { await runtime.run() }
        return SignedOutRig(time: time, unit: unit, server: server, account: registered.key, runtime: runtime, running: running)
    }

    /// Returns once no tracked task is busy and every external wait is one only the outside ends: a lease's local work
    /// on its thread and a Keychain call have answered.
    func rest() async {
        _ = await time.activity.quiescent(waitingOnlyOn: Self.outsideWaits)
    }

    /// Quits the process and waits for its run to end. The clock passes the first restart backoff first, so a lease
    /// still waiting it out (the defect a case reports) ends rather than leaving the run waiting for a clock that never
    /// moves.
    func quit() async {
        await runtime.quit(.terminating)
        await time.advance(by: SyncRestartStopTests.firstBackoff)
        await running.value
    }
}

/// What the rig could not do.
enum SignedOutRigMisuse: Error {
    /// The account has no registry row.
    case noRow
}

/// A silent homeserver whose every `/sync` fails at once as a request with no credentials to attach
/// (`NetworkFailure.authentication(.notSignedIn)`), as the request coordinator answers for a retired or soft-logged-out
/// account (EI 1.10); every other request waits on the silent server.
final class SignedOutSync: RequestSender {
    /// Where every other request waits.
    private let server: SilentHomeserver
    /// The `/sync` requests refused so far.
    private let syncs = Mutex(0)

    /// A server over `server`.
    init(server: SilentHomeserver) {
        self.server = server
    }

    /// The `/sync` requests refused so far.
    var syncRequests: Int {
        syncs.withLock { $0 }
    }

    /// Refuses a `/sync`; sends anything else to the silent server.
    func send<E: Endpoint>(_ endpoint: E, scope: RequestScope, options: SendOptions) async throws(NetworkFailure) -> Received<E.Response> {
        if endpoint is Sync {
            syncs.withLock { $0 += 1 }
            throw .authentication(.notSignedIn)
        }
        return try await server.send(endpoint, scope: scope, options: options)
    }

    /// The same as `send`.
    func read<E: ReadEndpoint>(_ endpoint: E, scope: RequestScope, options: ReadOptions) async throws(NetworkFailure) -> Received<E.Response> {
        try await send(endpoint, scope: scope, options: options.base)
    }
}

/// A sync-like loop whose every run counts itself, requests the lease's stop and exits `sessionEnded`.
private struct StoppingLoop: SupervisedLoop {
    /// `sync`.
    static let name = LoopName("sync")

    /// The lease's stop.
    let stop: SyncStopSwitch
    /// The runs so far.
    let runs: LoopRuns

    /// Counts the run, requests the stop and exits.
    func run(liveness: LivenessReporter) async throws(LoopExit) {
        runs.increment()
        stop.request(.requested)
        throw .sessionEnded
    }
}

/// The runs of a loop.
private final class LoopRuns: Sendable {
    /// The count.
    private let count = Mutex(0)

    /// One more run.
    func increment() {
        count.withLock { $0 += 1 }
    }

    /// The runs so far.
    var value: Int {
        count.withLock { $0 }
    }
}
