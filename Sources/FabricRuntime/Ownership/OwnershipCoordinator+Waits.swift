package import FabricAccount
internal import FabricCore
package import FabricStore
internal import Foundation
internal import os

/// The coordinator's waits and bookkeeping: the registry stage check, the waits for the app to quit and for a
/// change, the `ownershipUnavailable` timer, the hand-over to a waiting wipe, and the published state.
extension OwnershipCoordinator {
    /// Whether `account`'s registry stage lets a process own it (`active` or `softLoggedOut`, with an access this build
    /// knows).
    func stageIsOwnable(_ account: AccountKey) async -> Bool {
        await ownableRow(account) != nil
    }

    /// `account`'s registry row when its stage lets a process own it (`active` or `softLoggedOut`) and this build knows
    /// its access (an access a newer build wrote is not loadable, backbone 3.8, EI 1.36); the row read under the lock is
    /// the one the owner is built for (PN 1.3.2, 1.3.7).
    func ownableRow(_ account: AccountKey) async -> RegisteredAccount? {
        guard case .found(let row) = try? await environment.registry.account(account) else {
            return nil
        }
        switch (row.stage, row.access) {
        case (.active, .member), (.active, .guest), (.softLoggedOut, .member), (.softLoggedOut, .guest): return row
        case (.creating, _), (.retired, _), (.loggingOut, _), (.unknown, _), (_, .unknown): return nil
        }
    }

    /// Readers of `context`'s store (any process may read).
    nonisolated func openReaders(_ context: AccountContext) throws(StoreFailure) -> ReaderPool {
        try ReaderPool(store: context.store, connections: context.role.readerCount, profile: context.role.connectionProfile, sealing: context.sealing)
    }

    /// Waits until no UI role holds `app.lock`, or the loop is woken or cancelled.
    func waitForApp(slot: AccountSlot) async {
        let paths = environment.paths
        let changed = slot.changed
        let generation = changed.generation
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await RoleLock.waitForAppToQuit(paths) }
            group.addTask { await changed.wait(since: generation) }
            await group.next()
            group.cancelAll()
        }
    }

    /// Waits for a change of what the account waits on; in the agent, `ownershipUnavailable` is reported after two
    /// minutes of awake time without owning while no UI role runs (PN 1.10.2).
    func waitForChange(slot: AccountSlot, since generation: Int, unavailableAfter: Duration?) async {
        let changed = slot.changed
        guard let unavailableAfter else {
            await changed.wait(since: generation)
            return
        }
        let awake = OpenedClock.suspending(of: environment.time)
        let reported = await withTaskGroup(of: UnavailabilityTimer.self) { group in
            group.addTask {
                await changed.wait(since: generation)
                return .changed
            }
            group.addTask {
                do {
                    try await awake.sleep(for: unavailableAfter)
                    return .elapsed
                } catch {
                    return .changed
                }
            }
            let first = await group.next() ?? .changed
            if case .elapsed = first {
                return UnavailabilityTimer.elapsed
            }
            group.cancelAll()
            return .changed
        }
        guard case .elapsed = reported else {
            return
        }
        if case .notRunning = RoleLock.isAppRunning(environment.paths), let key = slots.first(where: { $0.value === slot })?.key {
            await environment.board.report(.problem(.ownershipUnavailable), from: .ownership, account: key)
        }
        await changed.wait(since: generation)
    }

    /// The `ownershipUnavailable` timer of a wait: the agent's waits on custody, the crash loop or an acquisition
    /// failure; never a wait for a logging-out stage or a UI role.
    func unavailableTimer(for reason: ObservingReason) -> Duration? {
        guard case .agent = environment.role.behaviour, case .blocked(let block) = reason else {
            return nil
        }
        switch block {
        case .stageNotOwnable, .outOfScope: return nil
        case .acquisition, .custody, .catchUpKeepsFailing, .composition: return Self.ownershipUnavailableAfter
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
            "account \(account.rawValue, privacy: .private(mask: .hash)) is \(String(describing: state), privacy: .public) as \(self.environment.role.processRole.rawValue, privacy: .public)")
        changes.publish(OwnershipChange(account: account, state: state))
    }
}

/// One account's mutable slot in the coordinator (actor-isolated through the coordinator).
final class AccountSlot {
    /// The state.
    var state = OwnershipState.observing(.lowerPriority)
    /// The runtime of the current lease.
    var runtime: AccountRuntime?
    /// Woken by every change the loop may wait on.
    let changed = WakeSignal()
    /// Notified once when the process quits, ending any wait for the lock (its generation is 0 until then).
    let quit = WakeSignal()
    /// Wipes waiting for the runtime's hand-over.
    var wipeWaiters: [CheckedContinuation<HandOver, Never>] = []
    /// Whether the process quits: no new acquisition.
    var quitting = false

    /// An empty slot.
    init() {}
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
    /// Observe for this reason until something changes.
    case wait(ObservingReason)
    /// A lease ran and ended.
    case ended(AccountRunEnd)
}

/// What the custody check allows.
enum CustodyStanding: Sendable {
    /// Usable with this identity.
    case usable(BoundIdentity)
    /// Not usable now.
    case refused
}

/// What taking the lock led to.
enum LeaseOutcome: Sendable {
    /// Held.
    case acquired(LeaseHolder)
    /// Refused for this reason.
    case refused(ObservingReason)
    /// Try again.
    case retry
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

/// How an `ownershipUnavailable` timer ended.
enum UnavailabilityTimer: Sendable {
    /// Something changed first.
    case changed
    /// Two minutes passed.
    case elapsed
}
