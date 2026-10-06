package import FabricAccount
package import FabricCore
internal import FabricE2EE
package import FabricStore
internal import Foundation
internal import os

/// The per-account ownership of one process (backbone 3.2, 3.3; PN 1.3.2, 1.3.3, 1.10.2): acquisition, yield,
/// escalation, the logout wipe's lease, and the account runtime of each lease.
///
/// One loop per account (`run(_:)`, a child of the process runtime) drives `OwnershipState`:
///
/// 1. the registry stage must be `active` or `softLoggedOut`;
/// 2. the agent waits on a dedicated thread while a UI role holds `app.lock`, and refuses an account whose crash-loop
///    count reached three at the store's current position and this build (`catchUpKeepsFailing`, PN 1.10.2);
/// 3. EI's custody check (`StoreCustody.check`) must find the store usable;
/// 4. the lease: the app tries the lock at once and, when another process holds it, posts `yieldRequested` and waits
///    on a dedicated thread while escalating by liveness (`YieldEscalation`: 10 s, or 120 s while the agent finishes a
///    response; the holder is confirmed by `HolderProbe` before `SIGTERM`); the agent blocks for the lock;
/// 5. under the lock, before the writer exists, the stage is read again: any stage but `active` or `softLoggedOut`
///    releases the lock (so a thread that blocked before `stoppingOwners` never owns a logging-out account), and the
///    agent checks `app.lock` once more;
/// 6. `AccountRuntime.start` builds the owner components and the lease runs until the runtime ends.
///
/// `acquireForWipe` (EI's `WipeLeaseProvider`) hands the journal's `wipingLocal` step the account's lease without
/// opening `owner.lock` a second time in this process: when this process owns the account, its runtime tears down
/// with `loggingOut` and the held lock moves to the wipe; otherwise the coordinator posts `yieldRequested` and takes
/// the lock itself.
///
/// ```swift
/// let coordinator = try OwnershipCoordinator(environment: environment, conditions: conditions, crashLoop: .notTracked)
/// group.addTask { await coordinator.run(account) }       // per account, in the process runtime
/// await coordinator.yieldAll(.terminating)                // the app quits
/// ```
package actor OwnershipCoordinator: WipeLeaseProvider {
    /// How often the app reads liveness while it waits for a yield.
    package static let livenessPoll: Duration = .seconds(1)
    /// How long the agent may stay without owning an account it should own before `ownershipUnavailable`.
    package static let ownershipUnavailableAfter: Duration = .seconds(120)

    /// The process's environment.
    private let environment: RuntimeEnvironment
    /// The process's path and wakes.
    private let conditions: ProcessConditions
    /// The agent's crash-loop count.
    private let crashLoop: CrashLoopTracking
    /// The account store's modules.
    private let modules: SchemaModuleSet
    /// Where the app reads the agent's yield liveness.
    private let liveness: any YieldLivenessSource
    /// The accounts this coordinator runs.
    private var slots: [AccountKey: AccountSlot] = [:]
    /// Ownership changes.
    private let changes = RuntimeBroadcast<OwnershipChange>()

    /// A coordinator for one process.
    package init(
        environment: RuntimeEnvironment, conditions: ProcessConditions, crashLoop: CrashLoopTracking, liveness: any YieldLivenessSource = NoYieldLiveness()
    ) throws(CompositionFailure) {
        self.environment = environment
        self.conditions = conditions
        self.crashLoop = crashLoop
        self.liveness = liveness
        do {
            modules = try AccountComposition.accountModules()
        } catch {
            throw .modules(error)
        }
    }

    /// Every later ownership change.
    package nonisolated func stateChanges() -> AsyncStream<OwnershipChange> {
        changes.subscribe()
    }

    /// `account`'s state.
    package func state(of account: AccountKey) -> OwnershipState {
        slots[account]?.state ?? .observing(.lowerPriority)
    }

    /// `account`'s runtime while this process owns it.
    package func runtime(of account: AccountKey) -> AccountRuntime? {
        slots[account]?.runtime
    }

    /// The runtimes of every account this process owns.
    package func ownedRuntimes() -> [AccountRuntime] {
        slots.values.compactMap(\.runtime)
    }

    /// Wakes `account`'s loop to re-read what it waits on (the registry changed, a commit moved the position, the
    /// machine woke, the sealing key answered).
    package func changed(_ account: AccountKey) {
        slots[account]?.changed.notify()
    }

    /// Wakes every account's loop.
    package func changedAll() {
        for slot in slots.values {
            slot.changed.notify()
        }
    }

    /// Yields `account` for `reason` if this process owns it (a `yieldRequested` in the agent, a `loggingOut` stage).
    package func yield(_ account: AccountKey, reason: YieldReason) {
        slots[account]?.runtime?.requestTeardown(TeardownRequest(reason: reason, lock: .release))
    }

    /// Yields every owned account and keeps every loop from acquiring again (the app quits, the agent stops).
    package func yieldAll(_ reason: YieldReason) {
        for slot in slots.values {
            slot.quitting = true
            slot.runtime?.requestTeardown(TeardownRequest(reason: reason, lock: .release))
            slot.changed.notify()
            slot.quit.notify()
        }
    }

    /// Runs the ownership of `registered` until the calling task is cancelled or the process quits.
    package func run(_ registered: RegisteredAccount) async {
        let key = registered.key
        let slot = AccountSlot()
        slots[key] = slot
        let context = AccountContext(account: registered, role: environment.role, environment: environment)
        while !Task.isCancelled, !slot.quitting {
            let generation = slot.changed.generation
            switch await attempt(context: context, slot: slot) {
            case .retry:
                continue
            case .wait(let reason):
                set(.observing(reason), for: key)
                await waitForChange(slot: slot, since: generation, unavailableAfter: unavailableTimer(for: reason))
            case .ended(let end):
                switch end {
                case .released(.loggingOut):
                    set(.observing(.blocked(.stageNotOwnable)), for: key)
                    await waitForChange(slot: slot, since: generation, unavailableAfter: nil)
                case .released, .fenced, .handedOver:
                    continue
                }
            }
        }
        set(.observing(.lowerPriority), for: key)
        slots[key] = nil
    }

    /// Hands the logout journal's wipe the account's lease (EI 1.11, PN 1.3.2): the own runtime's held lock when this
    /// process owns the account, otherwise a lock taken after any other holder yielded.
    package func acquireForWipe(_ account: AccountKey) async throws(WipeLeaseFailure) -> any WipeLease {
        if let slot = slots[account], let runtime = slot.runtime {
            let handed = await withCheckedContinuation { (continuation: CheckedContinuation<HandOver, Never>) in
                slot.wipeWaiters.append(continuation)
                runtime.requestTeardown(TeardownRequest(reason: .loggingOut, lock: .handOverForWipe))
            }
            if case .lock(let retained) = handed {
                Log.ownership.notice("handed the account's own lock to the logout wipe")
                return CoordinatorWipeLease(account: account, retained: retained)
            }
        }
        environment.signals.post(.yieldRequested(account))
        let store = StoreLocation(root: environment.paths, account: account)
        let acquirer = FileLeaseAcquirer(modules: modules)
        let role = environment.role.processRole
        let holder: LeaseHolder
        do {
            holder = LeaseHolder(try await acquirer.acquire(store, as: role, wait: .untilReleased))
        } catch {
            switch error {
            case .heldBy, .schemaTooNew, .storeNotInitialized: throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "wipe lease refused")))
            case .store(let failure): throw .store(failure)
            }
        }
        if Task.isCancelled {
            holder.release()
            throw .cancelled
        }
        return CoordinatorWipeLease(account: account, lease: holder)
    }

    /// One acquisition attempt and, when it succeeds, the lease's run.
    private func attempt(context: AccountContext, slot: AccountSlot) async -> AttemptOutcome {
        let key = context.key
        guard await stageIsOwnable(key) else {
            return .wait(.blocked(.stageNotOwnable))
        }
        if case .agent = environment.role.behaviour {
            if case .running = RoleLock.isAppRunning(environment.paths) {
                set(.observing(.lowerPriority), for: key)
                await waitForApp(slot: slot)
                return .retry
            }
            if let readers = try? openReaders(context), case .blocked = await crashLoop.isBlocked(key, readers: readers) {
                await environment.board.report(.problem(.catchUpKeepsFailing), from: .ownership, account: key)
                return .wait(.blocked(.catchUpKeepsFailing))
            }
        }
        let identity: BoundIdentity
        switch await custody(context) {
        case .usable(let bound): identity = bound
        case .refused: return .wait(.blocked(.custody))
        }
        set(.acquiring, for: key)
        let holder: LeaseHolder
        switch await lease(context: context, slot: slot) {
        case .acquired(let acquired): holder = acquired
        case .refused(let block): return .wait(block)
        case .retry: return .retry
        }
        guard await stageIsOwnable(key) else {
            holder.release()
            return .wait(.blocked(.stageNotOwnable))
        }
        if case .agent = environment.role.behaviour, case .running = RoleLock.isAppRunning(environment.paths) {
            holder.release()
            return .retry
        }
        guard let lease = holder.take() else {
            return .retry
        }
        let runtime: AccountRuntime
        do {
            runtime = try await AccountRuntime.start(
                context: context, environment: environment, lease: lease, identity: identity, conditions: conditions, crashLoop: crashLoop)
        } catch {
            Log.ownership.fault("the account runtime could not start: \(String(describing: error), privacy: .public)")
            if case .store(let failure) = error, let problem = StorageProblem(failure) {
                await environment.board.report(.problem(.storageUnavailable(problem)), from: .ownership, account: key)
            }
            return .wait(.blocked(.composition))
        }
        await environment.board.report(.clear, from: .ownership, account: key)
        slot.runtime = runtime
        set(.owning(runtime.generation), for: key)
        if slot.quitting {
            runtime.requestTeardown(TeardownRequest(reason: .terminating, lock: .release))
        }
        let end = await runtime.run()
        slot.runtime = nil
        deliver(end, to: slot)
        switch end {
        case .released, .handedOver:
            environment.signals.post(.ownershipReleased(key))
        case .fenced:
            Signposts.emit(.ownershipFenced)
            Log.ownership.fault("account \(key.rawValue, privacy: .private(mask: .hash)) fenced; observing")
        }
        return .ended(end)
    }

    /// The custody check (EI 1.7) and what its verdict means for health and the registry.
    private func custody(_ context: AccountContext) async -> CustodyStanding {
        let check = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        let deadline: KeychainDeadline =
            switch environment.role.behaviour {
            case .app: .launch
            case .agent: .background
            }
        let board = environment.board
        let key = context.key
        switch await check.check(key, deadline: deadline) {
        case .usable(let identity):
            await board.report(.clear, from: .custody, account: key)
            return .usable(identity)
        case .waitingForKey(.locked):
            return .refused
        case .waitingForKey(let reason):
            await board.report(.problem(.sealingKeyUnavailable(reason)), from: .custody, account: key)
            return .refused
        case .keyMissing(let loss):
            await board.report(.problem(.storeIntegrity(.keyMissing(loss))), from: .custody, account: key)
            return .refused
        case .retired(let reason):
            await board.report(.problem(.storeIntegrity(.retired(reason))), from: .custody, account: key)
            do {
                _ = try await AccountRetirement(registry: environment.registry).retire(key, reason: reason)
            } catch {
                Log.identity.error("a custody retirement could not be recorded: \(String(describing: error), privacy: .public)")
            }
            return .refused
        case .undecided:
            return .refused
        }
    }

    /// Takes the account's lock: at once, or after asking the holder to yield (app) or by blocking (agent).
    private func lease(context: AccountContext, slot: AccountSlot) async -> LeaseOutcome {
        let acquirer = FileLeaseAcquirer(modules: modules)
        let role = environment.role.processRole
        switch environment.role.behaviour {
        case .app:
            do {
                return .acquired(LeaseHolder(try await acquirer.acquire(context.store, as: role, wait: .immediate)))
            } catch {
                guard case .heldBy(let holder) = error else {
                    return await refusal(error, account: context.key)
                }
                environment.signals.post(.yieldRequested(context.key))
                set(.observing(.waitingForYield), for: context.key)
                return await waitForYield(context: context, holder: holder, quit: slot.quit)
            }
        case .agent:
            return await blockingAcquire(context: context, quit: slot.quit)
        }
    }

    /// Blocks for the lock on a dedicated thread until it is obtained or the process quits (`quit`); an abandoned wait
    /// releases whatever the thread obtains later.
    private func blockingAcquire(context: AccountContext, quit: WakeSignal) async -> LeaseOutcome {
        let acquirer = FileLeaseAcquirer(modules: modules)
        let role = environment.role.processRole
        let store = context.store
        let result = await withTaskGroup(of: BlockingAcquisition.self) { group in
            group.addTask {
                do throws(OwnershipFailure) {
                    return .acquired(LeaseHolder(try await acquirer.acquire(store, as: role, wait: .untilReleased)))
                } catch {
                    return .failed(error)
                }
            }
            group.addTask {
                await quit.wait(since: 0)
                return .cancelled
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
        switch result {
        case .acquired(let holder):
            if Task.isCancelled {
                holder.release()
                return .retry
            }
            return .acquired(holder)
        case .failed(let failure):
            return await refusal(failure, account: context.key)
        case .cancelled:
            return .retry
        }
    }

    /// The app's wait for a yield: the lock on a dedicated thread, raced with the escalation by liveness and with the
    /// process quitting (`quit`).
    private func waitForYield(context: AccountContext, holder: HolderRecord, quit: WakeSignal) async -> LeaseOutcome {
        let awake = MeasuredClock(environment.time.suspending)
        let liveness = liveness
        let probe = environment.probe
        let readers = try? openReaders(context)
        let account = context.key
        let acquirer = FileLeaseAcquirer(modules: modules)
        let role = environment.role.processRole
        let store = context.store
        let result = await withTaskGroup(of: BlockingAcquisition.self) { group in
            group.addTask {
                do throws(OwnershipFailure) {
                    return .acquired(LeaseHolder(try await acquirer.acquire(store, as: role, wait: .untilReleased)))
                } catch {
                    return .failed(error)
                }
            }
            group.addTask {
                await Self.escalate(account: account, holder: holder, awake: awake, liveness: liveness, readers: readers, probe: probe)
                return .cancelled
            }
            group.addTask {
                await quit.wait(since: 0)
                return .cancelled
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
        switch result {
        case .acquired(let acquired): return .acquired(acquired)
        case .failed(let failure): return await refusal(failure, account: account)
        case .cancelled: return .retry
        }
    }

    /// Escalates by liveness until cancelled (the lock was obtained): polls the agent's yield liveness and the store's
    /// commit counter, and past the threshold confirms the holder and sends `SIGTERM` (backbone 3.3).
    private static func escalate(
        account: AccountKey, holder: HolderRecord, awake: MeasuredClock, liveness: any YieldLivenessSource, readers: ReaderPool?, probe: any HolderProbe
    ) async {
        var escalation = YieldEscalation(requestedAt: awake.elapsed())
        var lastLiveness = await liveness.yieldLiveness(of: account)
        var lastCommit = await commitSeq(readers)
        while !Task.isCancelled {
            let now = awake.elapsed()
            let currentLiveness = await liveness.yieldLiveness(of: account)
            if currentLiveness != lastLiveness {
                escalation.observed(.responseProgress, at: now)
                lastLiveness = currentLiveness
            }
            let currentCommit = await commitSeq(readers)
            if currentCommit != lastCommit {
                escalation.observed(.commit, at: now)
                lastCommit = currentCommit
            }
            if case .escalate = escalation.decision(at: now) {
                await terminate(holder, probe: probe)
                escalation = YieldEscalation(requestedAt: now)
            }
            do {
                try await awake.sleep(for: livenessPoll)
            } catch {
                return
            }
        }
    }

    /// Confirms the holder is this bundle's headless role and sends it `SIGTERM`; anything else is never signalled.
    private static func terminate(_ holder: HolderRecord, probe: any HolderProbe) async {
        guard case .recorded(let identity) = holder, identity.role == .agent else {
            Log.ownership.notice("the lock holder is not the agent; waiting without escalation")
            return
        }
        switch await probe.identify(pid: identity.pid) {
        case .headlessRole:
            Log.ownership.notice("the agent did not yield in time; sending SIGTERM to pid \(identity.pid, privacy: .public)")
            await probe.terminate(pid: identity.pid)
        case .uiRole, .unconfirmed, .notRunning:
            Log.ownership.notice("the lock holder could not be confirmed as the agent; waiting")
        }
    }

    /// The store's commit counter, for liveness.
    private static func commitSeq(_ readers: ReaderPool?) async -> Int64 {
        guard let readers else {
            return 0
        }
        return (try? await readers.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().commitSeq.value }.value) ?? 0
    }

    /// What an acquisition failure means.
    private func refusal(_ failure: OwnershipFailure, account: AccountKey) async -> LeaseOutcome {
        switch failure {
        case .heldBy:
            return .retry
        case .schemaTooNew(let version):
            await environment.board.report(.problem(.storageUnavailable(.readOnly(version))), from: .ownership, account: account)
            return .refused(.blocked(.acquisition(failure)))
        case .storeNotInitialized:
            return .refused(.blocked(.acquisition(failure)))
        case .store(let store):
            if let problem = StorageProblem(store) {
                await environment.board.report(.problem(.storageUnavailable(problem)), from: .ownership, account: account)
            }
            return .refused(.blocked(.acquisition(failure)))
        }
    }

    /// Whether `account`'s registry stage lets a process own it (`active` or `softLoggedOut`).
    private func stageIsOwnable(_ account: AccountKey) async -> Bool {
        guard case .found(let row) = try? await environment.registry.account(account) else {
            return false
        }
        switch row.stage {
        case .active, .softLoggedOut: return true
        case .creating, .retired, .loggingOut, .unknown: return false
        }
    }

    /// Readers of `context`'s store (any process may read).
    private nonisolated func openReaders(_ context: AccountContext) throws(StoreFailure) -> ReaderPool {
        try ReaderPool(store: context.store, connections: ReaderCount.forRole(context.role.processRole), profile: ConnectionProfile(context.role.processRole), sealing: context.sealing)
    }

    /// Waits until no UI role holds `app.lock`, or the loop is woken or cancelled.
    private func waitForApp(slot: AccountSlot) async {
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
    private func waitForChange(slot: AccountSlot, since generation: Int, unavailableAfter: Duration?) async {
        let changed = slot.changed
        guard let unavailableAfter else {
            await changed.wait(since: generation)
            return
        }
        let awake = MeasuredClock(environment.time.suspending)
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
    private func unavailableTimer(for reason: ObservingReason) -> Duration? {
        guard case .agent = environment.role.behaviour, case .blocked(let block) = reason else {
            return nil
        }
        switch block {
        case .stageNotOwnable: return nil
        case .acquisition, .custody, .catchUpKeepsFailing, .composition: return Self.ownershipUnavailableAfter
        }
    }

    /// Hands a lease's end to the waiting wipe, if any.
    private func deliver(_ end: AccountRunEnd, to slot: AccountSlot) {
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
    private func set(_ state: OwnershipState, for account: AccountKey) {
        guard let slot = slots[account], slot.state != state else {
            return
        }
        slot.state = state
        Log.ownership.notice(
            "account \(account.rawValue, privacy: .private(mask: .hash)) is \(String(describing: state), privacy: .public) as \(self.environment.role.processRole.rawValue, privacy: .public)")
        changes.publish(OwnershipChange(account: account, state: state))
    }
}

/// One account's ownership state as published.
package struct OwnershipChange: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// Its new state.
    package let state: OwnershipState
}

/// Where the app reads the agent's yield liveness (`agent_account.yield_liveness`, PN 1.3.3).
package protocol YieldLivenessSource: Sendable {
    /// The counter for `account`, 0 when nothing was published.
    func yieldLiveness(of account: AccountKey) async -> Int64
}

extension AgentStatusStore: YieldLivenessSource {
    /// The counter, 0 when the file cannot be read.
    package func yieldLiveness(of account: AccountKey) async -> Int64 {
        (try? await yieldLivenessCounter(of: account)) ?? 0
    }
}

/// No liveness source (the agent, which never escalates, and hosts without `agent.sqlite`).
package struct NoYieldLiveness: YieldLivenessSource {
    /// The source.
    package init() {}

    /// Always 0.
    package func yieldLiveness(of account: AccountKey) async -> Int64 {
        0
    }
}

/// One account's mutable slot in the coordinator (actor-isolated through the coordinator).
private final class AccountSlot {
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

/// What a runtime handed to a waiting wipe.
private enum HandOver: Sendable {
    /// Its held lock.
    case lock(RetainedOwnerLock)
    /// Nothing: it released the lock (or was fenced) before the wipe asked.
    case none
}

/// What one attempt led to.
private enum AttemptOutcome: Sendable {
    /// Try again at once.
    case retry
    /// Observe for this reason until something changes.
    case wait(ObservingReason)
    /// A lease ran and ended.
    case ended(AccountRunEnd)
}

/// What the custody check allows.
private enum CustodyStanding: Sendable {
    /// Usable with this identity.
    case usable(BoundIdentity)
    /// Not usable now.
    case refused
}

/// What taking the lock led to.
private enum LeaseOutcome: Sendable {
    /// Held.
    case acquired(LeaseHolder)
    /// Refused for this reason.
    case refused(ObservingReason)
    /// Try again.
    case retry
}

/// How a blocking acquisition ended.
private enum BlockingAcquisition: Sendable {
    /// The lock is held.
    case acquired(LeaseHolder)
    /// The acquirer refused.
    case failed(OwnershipFailure)
    /// The wait was cancelled.
    case cancelled
}

/// How an `ownershipUnavailable` timer ended.
private enum UnavailabilityTimer: Sendable {
    /// Something changed first.
    case changed
    /// Two minutes passed.
    case elapsed
}
