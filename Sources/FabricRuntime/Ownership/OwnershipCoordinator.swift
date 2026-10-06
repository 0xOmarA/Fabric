package import FabricAccount
package import FabricCore
internal import FabricE2EE
internal import FabricStore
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
    /// Ownership changes.
    let changes = RuntimeBroadcast<OwnershipChange>()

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
