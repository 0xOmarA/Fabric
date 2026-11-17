package import FabricAccount
internal import FabricCore
package import FabricStore
internal import FabricSync
internal import Foundation
internal import os
internal import Synchronization

/// The coordinator's waits and bookkeeping: the registry stage check, the waits for the app to quit and for a
/// change or a backoff, the `ownershipUnavailable` timer, the hand-over to a waiting wipe, and the published state.
extension OwnershipCoordinator {
    /// `account`'s registry row as the stage check reads it, through the environment's account-set source (the registry
    /// in every composition root): ownable when its stage lets a process own it (`active` or `softLoggedOut`) and this
    /// build knows its access (an access a newer build wrote is not loadable, backbone 3.8, EI 1.36); the row read
    /// under the lock is the one the owner is built for (PN 1.3.2, 1.3.7). A read that fails says so, so the caller
    /// waits on the failure and its backoff, never on a stage it did not read (C15, CR-W13-163).
    func ownableRow(_ account: AccountKey) async -> RowRead {
        let lookup: RegistryLookup
        do throws(RegistryFailure) {
            lookup = try await environment.accountSetSource.account(account)
        } catch {
            Log.ownership.error("the account's registry row could not be read: \(cases: error)")
            return .unreadable(error)
        }
        guard case .found(let row) = lookup else {
            return .gone
        }
        switch (row.stage, row.access) {
        case (.active, .member), (.active, .guest), (.softLoggedOut, .member), (.softLoggedOut, .guest): return .ownable(row)
        case (.creating, _), (.retired, _), (.loggingOut, _), (.unknown, _), (_, .unknown): return .notOwnable
        }
    }

    /// The stage check before an attempt takes the lease: whether `account`'s row lets a process own it, and when it
    /// does not, what the account waits for (a change of the stage, or the backoff after a failed read).
    func stageCheck(_ account: AccountKey) async -> StageCheck {
        switch await ownableRow(account) {
        case .ownable: .pass
        case .gone: .gone
        case .notOwnable: .stop(.until(.blocked(.stageNotOwnable)))
        case .unreadable(let failure): .stop(AttemptWait(reason: .blocked(.registryUnreadable(failure)), cause: WaitCause(registry: failure)))
        }
    }

    /// Readers of `context`'s store (any process may read).
    nonisolated func openReaders(_ context: AccountContext) throws(StoreFailure) -> ReaderPool {
        try ReaderPool(
            store: context.store, connections: context.role.readerCount, profile: context.role.connectionProfile, sealing: context.sealing,
            census: environment.resources)
    }

    /// Waits until no UI role holds `app.lock`, the process quits (`yieldAll`), the plan or the registry changed after
    /// `standby` (the slot's `standby` generation the attempt read when it started), or the calling task is cancelled.
    ///
    /// The lock wait blocks a dedicated thread in `flock` that no cancellation reaches, so it is the process's one
    /// `AppStandby`, shared by every account's loop and started only when none runs: this wait waits for its signal,
    /// which a quit, a change or a cancellation leaves at once, and the next wait takes up the same thread, so a change
    /// never leaves a blocked thread behind. A change of the plan or the registry ends it so the attempt reads them
    /// again while the app runs, and the account's state says at once that it is out of scope or not ownable (agent
    /// access 2.4, PN 1.3.2); the app's commits (`changed(_:)`) do not, as nothing they change matters before the app
    /// quits. The quit is read from the slot's `quit` signal, whose generation stays 0 until the process quits, so a
    /// quit that came while the attempt read the registry, before this wait began, ends it too.
    func waitForApp(slot: AccountSlot, since standby: Int) async {
        let released = appStandby.released
        let generation = appStandby.begin(paths: environment.paths, activity: environment.time.activity)
        let quit = slot.quit
        let changed = slot.standby
        await withTrackedTaskGroup(in: environment.time.activity, of: Void.self) { group in
            group.addTask("ownership.appQuit") { await released.wait(since: generation) }
            group.addTask("ownership.appQuit.quit") { await quit.wait(since: 0) }
            group.addTask("ownership.appQuit.change") { await changed.wait(since: standby) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Waits for a change of what `account` waits on, or until the backoff's deadline when a transient failure stopped
    /// the attempt (CR-W13-163); in the agent, `ownershipUnavailable` is reported at the unavailable deadline (two
    /// minutes of awake time without owning, PN 1.10.2) while no UI role runs, and the wait goes on. The backoff runs on
    /// the loop's continuous clock and the unavailable timer on its suspending clock (backbone 3.7); the one due sooner
    /// is waited for first, and a sleep that moves only the continuous clock ends in a wake, which wakes every loop.
    func waitForChange(slot: AccountSlot, account: AccountKey, since generation: Int, deadlines: WaitDeadlines, clocks: LoopClocks) async {
        let changed = slot.changed
        if let unavailable = deadlines.unavailable, clocks.unavailableComesFirst(unavailable, before: deadlines.retry) {
            guard case .deadline = await clocks.awake.wait(until: unavailable, or: changed, since: generation) else {
                return
            }
            slot.retry.unavailableDeadlinePassed()
            if case .notRunning = RoleLock.isAppRunning(environment.paths) {
                await environment.board.report(.problem(.ownershipUnavailable), from: .ownership, account: account)
            }
        }
        guard let retry = deadlines.retry else {
            await changed.wait(since: generation)
            return
        }
        _ = await clocks.backoff.wait(until: retry, or: changed, since: generation)
    }

    /// The `ownershipUnavailable` timer of a wait: the agent's waits on custody, the crash loop, an unreadable registry
    /// row or an acquisition failure; never a wait for a logging-out stage or a UI role.
    func unavailableTimer(for reason: ObservingReason) -> Duration? {
        guard case .agent = environment.role.behaviour, case .blocked(let block) = reason else {
            return nil
        }
        switch block {
        case .stageNotOwnable, .outOfScope: return nil
        case .acquisition, .registryUnreadable, .custody, .catchUpKeepsFailing, .composition: return Self.ownershipUnavailableAfter
        }
    }

    /// Ends the waits of wipes that asked while an attempt was acquiring, when the attempt ended without a runtime: it
    /// released the lock, so each wipe takes it as for an account this process does not own (B-7).
    func endWipeWaits(of slot: AccountSlot) {
        let waiters = slot.wipeWaiters
        slot.wipeWaiters = []
        slot.pendingYield = nil
        for waiter in waiters {
            waiter.resume(returning: .none)
        }
    }

    /// Hands a lease's end to the waiting wipe, if any.
    func deliver(_ end: AccountRunEnd, to slot: AccountSlot) {
        let waiters = slot.wipeWaiters
        slot.wipeWaiters = []
        guard let first = waiters.first else {
            return
        }
        if case .handedOver(let lock) = end {
            first.resume(returning: .lock(lock))
        } else {
            first.resume(returning: .none)
        }
        for waiter in waiters.dropFirst() {
            waiter.resume(returning: .none)
        }
    }

    /// Records and publishes a state change, logged at notice (PN 1.3.2), and in the agent writes it to
    /// `agent.sqlite` for the app.
    func set(_ state: OwnershipState, for account: AccountKey) {
        guard let slot = slots[account], slot.state != state else {
            return
        }
        slot.state = state
        Log.ownership.notice(
            "account \(account.rawValue, privacy: .private(mask: .hash)) is \(cases: state) as \(self.environment.role.processRole.rawValue, privacy: .public)")
        changes.publish(OwnershipChange(account: account, state: state))
    }
}

/// One account's mutable slot in the coordinator (actor-isolated through the coordinator).
final class AccountSlot {
    /// The state.
    var state = OwnershipState.observing(.lowerPriority)
    /// The runtime of the current lease.
    var runtime: AccountRuntime?
    /// A yield asked for while the slot had no runtime yet: the acquisition was between its stage check and its runtime's
    /// start (B-7), when there was nothing to tear down. It is applied the moment the runtime exists; each acquisition
    /// starts without one, since its stage check under the lock already sees what an earlier yield was about.
    var pendingYield: TeardownRequest?
    /// Woken by every change the loop may wait on.
    let changed = WakeSignal()
    /// Woken by a change of the plan or the registry, which ends the agent's wait for the app (`waitForApp`) so the
    /// state follows while the app runs; the app's commits leave it alone.
    let standby = WakeSignal()
    /// Notified once when the process quits, ending any wait for the lock (its generation is 0 until then).
    let quit = WakeSignal()
    /// Wipes waiting for the runtime's hand-over.
    var wipeWaiters: [TrackedResumer<HandOver, Never>] = []
    /// Whether the process quits: no new acquisition.
    var quitting = false
    /// The account's arrival-journal switch (agent access 8.2), shared by every lease of the slot's context.
    var recording: ArrivalRecording?
    /// The loop's backoff after transient failures and the agent's unavailable timer (CR-W13-163).
    var retry = OwnershipRetry()

    /// An empty slot.
    init() {}
}

/// The agent's standby while the app runs (backbone 3.3): one dedicated thread blocks in `flock(app.lock, LOCK_SH)`
/// until the app lets go, for every account's loop of the process. A loop that finds the app running starts it unless
/// it runs (`begin`) and waits for `released`; a loop that stops waiting (a change, a quit) leaves the thread to the
/// next wait, so the process never blocks more than one thread on `app.lock`. The thread is a tracked root of the
/// process's activity, an external wait while it blocks (`RoleLock.appStandbyWaitSource`), and outlives a quitting
/// process's loops only until the app quits, when it lets go of the shared lock at once.
///
/// ```swift
/// let generation = standby.begin(paths: paths, activity: activity)
/// await standby.released.wait(since: generation)   // the app quit (or the lock cannot be taken at all)
/// ```
final class AppStandby: Sendable {
    /// Notified each time the thread returns: the app let go of `app.lock`.
    let released = WakeSignal()
    /// Whether the thread runs.
    private let running = Mutex(false)

    /// No thread yet.
    init() {}

    /// Starts the thread unless it runs, and returns the generation of `released` to wait from, read before a thread
    /// this call starts can return, so its release is never missed.
    func begin(paths: FabricPaths, activity: Activity) -> Int {
        let (generation, starts) = running.withLock { running -> (Int, Bool) in
            let generation = released.generation
            guard !running else {
                return (generation, false)
            }
            running = true
            return (generation, true)
        }
        if starts {
            activity.root("ownership.appStandby") { [self] in
                await RoleLock.waitForAppToQuit(paths)
                running.withLock { $0 = false }
                released.notify()
            }
        }
        return generation
    }
}

/// Whether the coordinator's process still runs its accounts.
enum CoordinatorPhase: Sendable, Equatable {
    /// Loops acquire and own.
    case running
    /// `yieldAll` ran: no loop acquires again and new loops return at once.
    case quitting
}

/// What a runtime handed to a waiting wipe.
enum HandOver: Sendable {
    /// Its held lock.
    case lock(RetainedOwnerLock)
    /// Nothing: it released the lock (or was fenced) before the wipe asked.
    case none
}

/// What one attempt led to.
enum AttemptOutcome: Sendable {
    /// Try again at once.
    case retry
    /// Observe until something changes or, after a transient failure, the backoff passes.
    case wait(AttemptWait)
    /// A lease ran and ended.
    case ended(AccountRunEnd)
    /// The registry holds no row for the account any more (its sign-out or removal finished): its loop ends.
    case gone
}

/// Why an attempt stopped short of owning: the published reason and what ends the wait (CR-W13-163).
struct AttemptWait: Sendable, Equatable {
    /// The state's reason.
    let reason: ObservingReason
    /// Whether a backoff tries again, or only a change.
    let cause: WaitCause

    /// A stop that only a change ends.
    static func until(_ reason: ObservingReason) -> AttemptWait {
        AttemptWait(reason: reason, cause: .condition)
    }
}

/// What the custody check allows.
enum CustodyStanding: Sendable {
    /// Usable with this identity.
    case usable(BoundIdentity)
    /// Not usable now, for a condition or a failed read of the store's binding.
    case refused(WaitCause)
}

/// What taking the lock led to.
enum LeaseOutcome: Sendable {
    /// Held.
    case acquired(LeaseHolder)
    /// Refused: the reason and what ends the wait.
    case refused(AttemptWait)
    /// Try again.
    case retry
}

/// What reading the account's registry row found (the stage check before the lease and under it).
enum RowRead: Sendable {
    /// A row whose stage and access a process may own.
    case ownable(RegisteredAccount)
    /// A row whose stage or access rules ownership out.
    case notOwnable
    /// The registry holds no row for the account: it was signed out or removed, and its key is never used again (each
    /// sign-in makes a new one).
    case gone
    /// The read failed: nothing is known about the stage.
    case unreadable(RegistryFailure)
}

/// What the stage check before the lease decided.
enum StageCheck: Sendable {
    /// The stage lets the attempt go on.
    case pass
    /// The attempt stops and waits so.
    case stop(AttemptWait)
    /// The account has no registry row any more.
    case gone
}

/// How a blocking acquisition ended.
enum BlockingAcquisition: Sendable {
    /// The lock is held.
    case acquired(LeaseHolder)
    /// The acquirer refused.
    case failed(OwnershipFailure)
    /// The wait was cancelled.
    case cancelled
}
