package import FabricAccount
package import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricSync
internal import Foundation
internal import os

/// The per-account ownership of one process (backbone 3.2, 3.3; PN 1.3.2, 1.3.3, 1.10.2): acquisition, yield,
/// escalation, the logout wipe's lease, and the account runtime of each lease.
///
/// One loop per account (`run(_:)`, a child of the process runtime) drives `OwnershipState`:
///
/// 1. the process's ownership plan must admit the account (agent access 2.4: a serving agent owns only demanded
///    accounts), and the registry stage must be `active` or `softLoggedOut`;
/// 2. the agent waits on a dedicated thread while a UI role holds `app.lock` (one thread for every account, `AppStandby`;
///    a change of the plan or the registry meanwhile ends the account's wait, so its state follows at once), and
///    refuses an account whose crash-loop count reached three at the store's current position and this build
///    (`catchUpKeepsFailing`, PN 1.10.2);
/// 3. EI's custody check (`StoreCustody.check`) must find the store usable;
/// 4. the lease: the app tries the lock at once and, when another process holds it, posts `yieldRequested` and waits
///    on a dedicated thread while escalating by liveness (`YieldEscalation`: 10 s, or 120 s while the agent finishes a
///    response; the holder is confirmed by `HolderProbe` before `SIGTERM`); the agent blocks for the lock;
/// 5. under the lock, before the writer exists, the stage is read again: any stage but `active` or `softLoggedOut`
///    releases the lock (so a thread that blocked before `stoppingOwners` never owns a logging-out account), and the
///    agent checks `app.lock` once more; the owner is built for the access of the row read here (PN 1.3.7), so an
///    access the upgrade changed is composed at the next acquisition (`YieldReason.accessChanged`);
/// 6. `AccountRuntime.start` builds the owner components and the lease runs until the runtime ends.
///
/// An attempt that stops waits for a change of what stopped it (the registry, the scope, the sealing key, a released
/// lock, a wake). When a transient failure stopped it (the registry row, the custody check's binding read, the lease's
/// open or the owner's first store work failed `busy`, `io` or with a full disk), it also tries again after backbone
/// 4.6's `mustSucceed` backoff on the process's continuous clock, in both roles (`OwnershipRetry`, CR-W13-163): no
/// signal says when such a failure passes, and a failed read is never taken for a stage, a key or a lock it did not
/// read. A refusal that waits for a change (a newer schema, a store not initialised, a missing key, a corrupt store)
/// stays one.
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
    let environment: RuntimeEnvironment
    /// The process's path and wakes.
    let conditions: ProcessConditions
    /// The agent's crash-loop count.
    let crashLoop: CrashLoopTracking
    /// The account store's modules.
    let modules: SchemaModuleSet
    /// Where the app reads the agent's yield liveness.
    let liveness: any YieldLivenessSource
    /// The accounts this coordinator runs.
    var slots: [AccountKey: AccountSlot] = [:]
    /// The agent's one wait for the app to quit, which every account's loop shares while the app runs.
    let appStandby = AppStandby()
    /// Whether the process quits: once `yieldAll` ran, no loop acquires again, including the loop of an account whose
    /// `run(_:)` had not reached the coordinator yet.
    var phase = CoordinatorPhase.running
    /// Ownership changes.
    let changes = TrackedFanOut<OwnershipChange>(buffering: .bufferingNewest(64))
    /// Which accounts this process may acquire and how their owners post (agent access 2.3, 2.4); every ownable
    /// account, posting as usual, until the process's standing says otherwise.
    private(set) var plan = OwnershipPlan.everyOwnable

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
    package nonisolated func stateChanges() -> TrackedStream<OwnershipChange> {
        changes.subscribe()
    }

    /// `account`'s state.
    package func state(of account: AccountKey) -> OwnershipState {
        slots[account]?.state ?? .observing(.lowerPriority)
    }

    /// Notified once the process quits (`yieldAll`), after which no account is owned here again; its generation is above
    /// 0 from then on. A wait for an owner (`OwnerAccess.runtime`) ends on it instead of at its bound.
    package nonisolated let quitSignal = WakeSignal()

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

    /// Wakes every account's loop (the registry changed, the machine woke, the safety pass), the agent's standby while
    /// the app runs included, so a stage the registry now holds is reported at once.
    package func changedAll() {
        for slot in slots.values {
            slot.changed.notify()
            slot.standby.notify()
        }
    }

    /// Applies the process's ownership plan (agent access 2.4): an owned account the new scope leaves out, or whose
    /// owner posts with another profile, yields with `planChanged`; every loop re-reads, so an account the scope now
    /// admits is acquired and one it left waits `outOfScope`. Nothing restarts: the episode keeps running.
    package func apply(_ next: OwnershipPlan) {
        guard next != plan else {
            return
        }
        plan = next
        for (key, slot) in slots {
            if let runtime = slot.runtime, !next.scope.admits(key) || runtime.composedPosting != next.posting {
                runtime.requestTeardown(TeardownRequest(reason: .planChanged, lock: .release))
            }
            slot.changed.notify()
            slot.standby.notify()
        }
    }

    /// Yields `account` for `reason` if this process owns it (a `yieldRequested` in the agent, a `loggingOut` stage). A
    /// yield that finds the account's runtime still starting (the slot acquiring, no runtime yet) is kept and applied
    /// once the runtime exists, so it is never lost and a wipe waiting for the lock gets it (B-7).
    package func yield(_ account: AccountKey, reason: YieldReason) {
        guard let slot = slots[account] else {
            return
        }
        let request = TeardownRequest(reason: reason, lock: .release)
        guard let runtime = slot.runtime else {
            if case .acquiring = slot.state, slot.pendingYield == nil {
                slot.pendingYield = request
            }
            return
        }
        runtime.requestTeardown(request)
    }

    /// Agent access changed (`agentAccessChanged`, agent access 8.2): each account's arrival journal is switched on or
    /// off as the registry's grant rows say now, so a newly granted account records from its next commit and a revoked
    /// one stops (and has its journal deleted by the next write).
    package func agentAccessChanged() async {
        for (account, slot) in slots {
            guard let recording = slot.recording else {
                continue
            }
            recording.set(await environment.grantPresence.journal(for: account))
        }
    }

    /// Yields every owned account and keeps every loop from acquiring again (the app quits, the agent stops); a
    /// `run(_:)` that reaches the coordinator later returns without acquiring.
    package func yieldAll(_ reason: YieldReason) {
        phase = .quitting
        quitSignal.notify()
        for slot in slots.values {
            slot.quitting = true
            slot.runtime?.requestTeardown(TeardownRequest(reason: reason, lock: .release))
            slot.changed.notify()
            slot.quit.notify()
        }
    }

    /// Runs the ownership of `registered` until the calling task is cancelled, the process quits, or the registry holds
    /// no row for the account any more (its sign-out or removal finished, so nothing of it is ever owned again); returns
    /// at once when the process quits before this account's loop started. The phase check and the slot's creation run in one
    /// actor turn, so a `yieldAll` either finds the slot or comes before the check.
    package func run(_ registered: RegisteredAccount) async {
        guard case .running = phase else {
            return
        }
        let key = registered.key
        let slot = AccountSlot()
        slots[key] = slot
        let context = AccountContext(account: registered, role: environment.role, environment: environment, lock: await storedLock(of: key))
        slot.recording = context.arrivals.recording
        let clocks = LoopClocks(time: environment.time)
        loop: while !Task.isCancelled, !slot.quitting {
            let generation = slot.changed.generation
            let outcome = await attempt(context: context, slot: slot)
            switch outcome {
            case .ended: break
            case .retry, .wait, .gone: endWipeWaits(of: slot)
            }
            switch outcome {
            case .retry:
                continue
            case .gone:
                Log.ownership.notice("account \(key.rawValue, privacy: .private(mask: .hash)) has no registry row any more; its ownership loop ends")
                break loop
            case .wait(let wait):
                set(.observing(wait.reason), for: key)
                let deadlines = slot.retry.deadlines(
                    after: wait.cause, timer: unavailableTimer(for: wait.reason), clocks: clocks, jitter: environment.syncJitter.next())
                await waitForChange(slot: slot, account: key, since: generation, deadlines: deadlines, clocks: clocks)
            case .ended(let end):
                slot.retry.restart()
                switch end {
                case .released(.loggingOut):
                    set(.observing(.blocked(.stageNotOwnable)), for: key)
                    await waitForChange(slot: slot, account: key, since: generation, deadlines: .changeOnly, clocks: clocks)
                case .released, .fenced, .handedOver:
                    continue
                }
            }
        }
        set(.observing(.lowerPriority), for: key)
        slots[key] = nil
    }

    /// The lock the registry stores for `account` (CR-W12-72), which its restriction watch starts from; a registry that
    /// cannot be read is taken as storing none, which the account's next refused request corrects.
    private func storedLock(of account: AccountKey) async -> StoredLock {
        do throws(RegistryFailure) {
            return try await environment.registry.lock(of: account)
        } catch {
            Log.ownership.error("the stored account lock could not be read: \(cases: error)")
            return .unlocked
        }
    }

    /// One acquisition attempt and, when it succeeds, the lease's run. A stop says what keeps the account from being
    /// owned and whether a backoff tries again (`AttemptWait`, CR-W13-163).
    private func attempt(context: AccountContext, slot: AccountSlot) async -> AttemptOutcome {
        let key = context.key
        // Read in the turn the attempt starts, so a plan or registry change while the stage check reads ends the wait
        // for the app below.
        let standby = slot.standby.generation
        guard plan.scope.admits(key) else {
            return .wait(.until(.blocked(.outOfScope)))
        }
        switch await stageCheck(key) {
        case .pass: break
        case .stop(let wait): return .wait(wait)
        case .gone: return .gone
        }
        if case .agent = environment.role.behaviour {
            if case .running = RoleLock.isAppRunning(environment.paths) {
                set(.observing(.lowerPriority), for: key)
                slot.retry.restart()
                await waitForApp(slot: slot, since: standby)
                return .retry
            }
            if let readers = try? openReaders(context), case .blocked = await crashLoop.isBlocked(key, readers: readers) {
                await environment.board.report(.problem(.catchUpKeepsFailing), from: .ownership, account: key)
                return .wait(.until(.blocked(.catchUpKeepsFailing)))
            }
        }
        let identity: BoundIdentity
        switch await custody(context) {
        case .usable(let bound): identity = bound
        case .refused(let cause): return .wait(AttemptWait(reason: .blocked(.custody), cause: cause))
        }
        slot.pendingYield = nil
        set(.acquiring, for: key)
        let holder: LeaseHolder
        switch await lease(context: context, slot: slot) {
        case .acquired(let acquired): holder = acquired
        case .refused(let wait): return .wait(wait)
        case .retry: return .retry
        }
        let row: RegisteredAccount
        switch await ownableRow(key) {
        case .ownable(let read):
            row = read
        case .notOwnable:
            holder.release()
            return .wait(.until(.blocked(.stageNotOwnable)))
        case .gone:
            holder.release()
            return .gone
        case .unreadable(let failure):
            holder.release()
            return .wait(AttemptWait(reason: .blocked(.registryUnreadable(failure)), cause: WaitCause(registry: failure)))
        }
        if case .agent = environment.role.behaviour, case .running = RoleLock.isAppRunning(environment.paths) {
            holder.release()
            return .retry
        }
        guard plan.scope.admits(key) else {
            holder.release()
            return .wait(.until(.blocked(.outOfScope)))
        }
        guard let lease = holder.take() else {
            return .retry
        }
        context.arrivals.recording.set(await environment.grantPresence.journal(for: key))
        let runtime: AccountRuntime
        do {
            runtime = try await AccountRuntime.start(
                context: context.reading(row, posting: plan.posting), environment: environment, lease: lease, identity: identity, conditions: conditions,
                crashLoop: crashLoop)
        } catch {
            Log.ownership.fault("the account runtime could not start: \(cases: error)")
            guard case .store(let failure) = error else {
                return .wait(.until(.blocked(.composition)))
            }
            if let problem = StorageProblem(failure) {
                await environment.board.report(.problem(.storageUnavailable(problem)), from: .ownership, account: key)
            }
            return .wait(AttemptWait(reason: .blocked(.composition), cause: WaitCause(store: failure)))
        }
        await environment.board.report(.clear, from: .ownership, account: key)
        environment.census.enroll(runtime)
        slot.runtime = runtime
        set(.owning(runtime.generation), for: key)
        if slot.quitting {
            runtime.requestTeardown(TeardownRequest(reason: .terminating, lock: .release))
        } else if let pending = slot.pendingYield {
            slot.pendingYield = nil
            Log.ownership.notice("a yield asked for while the account's runtime started is applied now")
            runtime.requestTeardown(pending)
        } else if !plan.scope.admits(key) || runtime.composedPosting != plan.posting {
            runtime.requestTeardown(TeardownRequest(reason: .planChanged, lock: .release))
        }
        let end = await runtime.run { [self] state in await self.set(state, for: key) }
        slot.runtime = nil
        environment.census.ended(key, generation: runtime.generation)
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

    /// The custody check (EI 1.7) and what its verdict means for health and the registry. A check that cannot read
    /// the store's binding because the store cannot be read (a full disk, an I/O failure, a damaged file) shows that
    /// storage problem until a later check finds the store usable (backbone 5.2: storage failures are visible), and a
    /// `busy`, `io` or full-disk failure is checked again after the backoff (CR-W13-163). Every other refusal waits
    /// for a change: the sealing key's answer, unlock or wake (EI 1.6), the user's choice, a registry change.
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
            return .refused(.condition)
        case .waitingForKey(let reason):
            await board.report(.problem(.sealingKeyUnavailable(reason)), from: .custody, account: key)
            return .refused(.condition)
        case .keyMissing(let loss):
            await board.report(.problem(.storeIntegrity(.keyMissing(loss))), from: .custody, account: key)
            return .refused(.condition)
        case .retired(let reason):
            await board.report(.problem(.storeIntegrity(.retired(reason))), from: .custody, account: key)
            do {
                _ = try await AccountRetirement(registry: environment.registry).retire(key, reason: reason)
            } catch {
                Log.identity.error("a custody retirement could not be recorded: \(cases: error)")
            }
            return .refused(.condition)
        case .undecided(.binding(.store(let failure))):
            if let problem = StorageProblem(failure) {
                await board.report(.problem(.storageUnavailable(problem)), from: .custody, account: key)
            }
            return .refused(WaitCause(store: failure))
        case .undecided:
            return .refused(.condition)
        }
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
