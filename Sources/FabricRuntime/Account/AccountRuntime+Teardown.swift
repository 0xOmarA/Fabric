internal import FabricAccount
internal import FabricCore
internal import FabricE2EE
internal import FabricNotify
package import FabricStore
internal import FabricSync
internal import FabricWork
internal import Synchronization
internal import os

/// The last steps of a lease's teardown (PN 1.3.2, 1.8.3; EI 1.10): the reconciler's bounded last pass, the wait for an in-flight token refresh, and the writer's close or hand-over.
extension AccountRuntime {
    /// The reconciler's last pass, bounded at 1 s (PN 1.8.3) on the runtime's continuous clock: the owner builds the
    /// reconciler over `environment.time`, and `PresentationReconciler.finalPass()` races the pass against
    /// `PresentationReconciler.finalPassBound` on that clock itself. The teardown adds no bound of its own: a second race
    /// here cancelled the same pass at the same instant, on the real clock, where no test could reach it.
    func finalPass() async {
        await owner.reconciler.finalPass()
    }

    /// Lets a token refresh that runs now commit, waiting at most `refreshSettleBound` on the refresher's continuous
    /// clock (`environment.time`), and closes the refresher for the rest of the teardown (EI 1.10, backbone 3.3). The
    /// wait follows the running refresh itself (`TokenRefresher.finishInFlight(within:)`), never the stored
    /// `refresh_state`: a marker left `inFlight` by a refresh that failed transiently, ended the session or was cut by a
    /// kill has no refresh to wait for, and the next owner replays it. Waiting on the marker kept every such teardown
    /// for the whole bound, a sign-out everywhere or a deactivation among them.
    func settleRefresh() async {
        guard case .running(let refresher) = owner.refresher else {
            return
        }
        if case .abandoned = await refresher.finishInFlight(within: Self.refreshSettleBound) {
            Log.identity.notice("a token refresh still ran at the teardown's bound; the next owner replays it")
        }
    }

    /// A retirement's teardown (EI 1.34): the gate of the intent engine's requests closes, so no request starts and no
    /// step is started, and the requests already on the wire get at most `wireSettleBound` to finish and record their
    /// answers before the engine is stopped. A deactivation or a sign-out everywhere whose 2xx was on its way when
    /// another request had the device's end recorded is then recorded as succeeded, as the server said; a parked or
    /// queued command has nothing on the wire and does not hold the teardown.
    func settleRequestsOnTheWire() async {
        let wire = owner.wire
        let onWire = wire.onWire
        guard await wire.close(settlingWithin: Self.wireSettleBound, on: environment.time) else {
            Log.intents.notice("a request was still on the wire at the retirement's bound; its answer is not recorded")
            return
        }
        if onWire > 0 {
            Log.intents.notice("the requests on the wire at the retirement recorded their answers before the owner let go")
        }
    }

    /// EI 1.10 step 4, before the lease's first sync and first intent: a refresh a kill, a yield or a transient failure
    /// left `inFlight` is replayed as this owner's first request, inside the server's reuse grace, and a token the
    /// homeserver-clock estimate shows expired is refreshed before any request is spent on a certain rejection
    /// (`TokenRefresher.prepareForRequests`). A teardown requested meanwhile does not wait for it beyond the refresh
    /// bound: it settles the refresh as every teardown does (`finishInFlight(within:)`, which aborts it at the bound and
    /// leaves the marker for the next owner), and the lease then starts no loop. A refresh aborted at the bound ends its
    /// own child too, in either order with the teardown's, so a requested teardown decides the answer whichever child the
    /// group returned first.
    func prepareRequests(until teardown: WakeSignal) async -> RequestPreparation {
        guard case .running(let refresher) = owner.refresher else {
            return .ready
        }
        return await withTrackedTaskGroup(in: environment.time.activity, of: RequestPreparation.self) { group in
            group.addTask("owner.prepareRequests") {
                if case .attempted(let outcome) = await refresher.prepareForRequests() {
                    Log.identity.notice("the owner's first request was a refresh: \(cases: outcome)")
                }
                return .ready
            }
            group.addTask("owner.prepareTeardown") {
                await teardown.wait(since: 0)
                guard !Task.isCancelled else {
                    return .ready
                }
                if case .abandoned = await refresher.finishInFlight(within: Self.refreshSettleBound) {
                    Log.identity.notice("the owner's first refresh still ran at the teardown's bound; the next owner replays it")
                }
                return .teardownRequested
            }
            let first = await group.next() ?? .teardownRequested
            group.cancelAll()
            return teardown.generation > 0 ? .teardownRequested : first
        }
    }

    /// Closes the writer: releases the lock, or keeps it for the wipe.
    func close(reason: YieldReason, lock: LockDisposition) async -> AccountRunEnd {
        switch lock {
        case .release:
            await owner.writer.release()
            await notice(.observing(.lowerPriority))
            if reason == .fenced {
                return .fenced
            }
            await owner.crashLoop.orderlyRelease(account)
            return .released(reason)
        case .handOverForWipe:
            switch await owner.writer.releaseRetainingLock() {
            case .retained(let held):
                return .handedOver(held)
            case .alreadyReleased:
                return .fenced
            }
        }
    }

    /// Logs an ownership transition at notice (PN 1.3.2).
    func notice(_ state: OwnershipState) async {
        Log.ownership.notice(
            "account \(self.account.rawValue, privacy: .private(mask: .hash)) \(cases: state), generation \(self.generation.value, privacy: .public)")
    }

    /// Runs `body` until `stop` fires, then cancels it; both are tracked children of `activity`, the runtime's
    /// `environment.time.activity`, so a manual clock sees the loop's waits and the stop's.
    static func until(_ stop: WakeSignal, in activity: Activity, _ body: @escaping @Sendable () async -> LoopEnd) async -> LoopEnd {
        await withTrackedTaskGroup(in: activity, of: LoopEnd.self) { group in
            group.addTask("ownerLoop") { await body() }
            group.addTask("ownerLoop.stop") {
                await stop.wait(since: 0)
                return .stopped
            }
            let first = await group.next() ?? .stopped
            group.cancelAll()
            return first
        }
    }
}

/// How a lease ended.
package enum AccountRunEnd: Sendable {
    /// The owner yielded for this reason and released the lock.
    case released(YieldReason)
    /// The writer was fenced: another generation owns the store.
    case fenced
    /// The lock is held for the logout journal's wipe.
    case handedOver(RetainedOwnerLock)
}

/// Why an account's owner components could not be started.
package enum AccountStartFailure: Error, Sendable, Equatable {
    /// The composition is inconsistent (a Fabric bug).
    case composition(CompositionFailure)
    /// The store failed (writer, readers, migrations, the first transaction, the inbox).
    case store(StoreFailure)
    /// The boot session could not be read, so the identity gate cannot run (EI 1.7, backbone F20).
    case hostIdentity
}

/// How the lease's preparation of its first request ended.
enum RequestPreparation: Sendable, Equatable {
    /// Done: the loops start.
    case ready
    /// A teardown came first; its refresh is settled and no loop starts.
    case teardownRequested
}

/// How one child of the runtime's task group ended.
enum LoopEnd: Sendable, Equatable {
    /// The teardown was requested.
    case teardownRequested
    /// The sync loop returned (its stop took effect).
    case syncEnded
    /// The reconciler's loop ended.
    case reconcilerEnded
    /// A loop or helper stopped on request.
    case stopped
    /// A loop lost ownership.
    case fenced
}

/// The requested teardown, shared with the helpers that read it.
final class TeardownBox: Sendable {
    /// The request, once made.
    let state = Mutex<TeardownRequest?>(nil)

    /// Nothing requested.
    init() {}

    /// The request, absent before one is made.
    var current: TeardownRequest? {
        state.withLock { $0 }
    }
}

/// Whether a loop saw the writer fenced, shared by the runtime's children.
final class FenceFlag: Sendable {
    /// Whether fenced.
    let standing = Mutex(FenceStanding.current)

    /// Not fenced yet.
    init() {}

    /// Records that a loop lost ownership.
    func mark() {
        standing.withLock { $0 = .fenced }
    }

    /// Whether a loop lost ownership.
    var isFenced: Bool {
        standing.withLock { $0 } == .fenced
    }
}

/// Whether a loop saw the writer fenced.
enum FenceStanding: Sendable, Equatable {
    /// Not fenced.
    case current
    /// Fenced.
    case fenced
}

extension YieldReason {
    /// The precedence of reasons: `fenced` over `loggingOut` over `terminating` over `requested` and `retired`.
    var strength: Int {
        switch self {
        case .requested, .retired, .accessChanged, .planChanged: 0
        case .terminating: 1
        case .loggingOut: 2
        case .fenced: 3
        }
    }
}
