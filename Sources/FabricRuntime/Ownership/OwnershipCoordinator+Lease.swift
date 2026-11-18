package import FabricAccount
package import FabricCore
internal import FabricStore
internal import Foundation
internal import os

/// The lease step of an acquisition attempt (backbone 3.2, 3.3; PN 1.3.3): the app's immediate try, its wait for a
/// yield raced with the escalation by liveness, the agent's blocking acquisition, the logout wipe's lease, and what a
/// refusal means.
extension OwnershipCoordinator {
    /// Takes the account's lock: at once, or after asking the holder to yield (app) or by blocking (agent).
    func lease(context: AccountContext, slot: AccountSlot) async -> LeaseOutcome {
        let acquirer = FileLeaseAcquirer(modules: modules, process: environment.process, census: environment.resources)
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

    /// Hands the logout journal's wipe the account's lease (EI 1.11, PN 1.3.2): the own runtime's held lock when this
    /// process owns the account, otherwise a lock taken after any other holder yielded. Cancelling the caller ends a
    /// wait for that holder at once (`cancelled`); a lock the abandoned wait obtains later is released. An account
    /// directory another process's journal already retired, before the lock was opened or while this one waited for
    /// it, ends with `alreadyWiped`, and the directory is not created again.
    package func acquireForWipe(_ account: AccountKey) async throws(WipeLeaseFailure) -> any WipeLease {
        if let slot = slots[account], slot.runtime == nil, case .acquiring = slot.state {
            // This process is taking the lock for its own runtime (B-7): opening `owner.lock` again would wait on its own
            // descriptor, so the wipe waits for the hand-over the runtime makes as soon as it exists, or, when the attempt
            // ends without one, for its end, after which the lock is free.
            let handed = await TrackedContinuation.wait { (resumer: TrackedResumer<HandOver, Never>) in
                slot.wipeWaiters.append(resumer)
                slot.pendingYield = TeardownRequest(reason: .loggingOut, lock: .handOverForWipe)
            }
            if case .lock(let retained) = handed {
                Log.ownership.notice("handed the account's own lock to the logout wipe once its runtime started")
                return CoordinatorWipeLease(account: account, retained: retained)
            }
        }
        if let slot = slots[account], let runtime = slot.runtime {
            let handed = await TrackedContinuation.wait { (resumer: TrackedResumer<HandOver, Never>) in
                slot.wipeWaiters.append(resumer)
                runtime.requestTeardown(TeardownRequest(reason: .loggingOut, lock: .handOverForWipe))
            }
            if case .lock(let retained) = handed {
                Log.ownership.notice("handed the account's own lock to the logout wipe")
                return CoordinatorWipeLease(account: account, retained: retained)
            }
        }
        environment.signals.post(.yieldRequested(account))
        let store = StoreLocation(root: environment.paths, account: account)
        let acquirer = FileLeaseAcquirer(modules: modules, process: environment.process, census: environment.resources)
        let role = environment.role.processRole
        let holder: LeaseHolder
        switch await Self.acquireUntilReleased(acquirer: acquirer, store: store, role: role, census: environment.resources) {
        case .acquired(let acquired):
            holder = acquired
        case .failed(.accountDirectoryMissing):
            Log.ownership.notice("the account directory was already wiped; no wipe lease is taken")
            throw .alreadyWiped
        case .failed(.heldBy), .failed(.schemaTooNew), .failed(.storeNotInitialized):
            throw .store(.constraint(ConstraintName(kind: .storeInvariant, detail: "wipe lease refused")))
        case .failed(.store(let failure)):
            throw .store(failure)
        case .cancelled:
            throw .cancelled
        }
        if Task.isCancelled {
            holder.release()
            throw .cancelled
        }
        return CoordinatorWipeLease(account: account, lease: holder)
    }

    /// Blocks for the lock on a dedicated thread until it is obtained or the process quits (`quit`); a quit returns at
    /// once, and the abandoned wait releases whatever the thread obtains later (`acquireUntilReleased`).
    func blockingAcquire(context: AccountContext, quit: WakeSignal) async -> LeaseOutcome {
        let acquirer = FileLeaseAcquirer(modules: modules, process: environment.process, census: environment.resources)
        let role = environment.role.processRole
        let store = context.store
        let census = environment.resources
        let result = await withTrackedTaskGroup(in: environment.time.activity, of: BlockingAcquisition.self) { group in
            group.addTask("ownership.lease.blocking") {
                await Self.acquireUntilReleased(acquirer: acquirer, store: store, role: role, census: census)
            }
            group.addTask("ownership.lease.quit") {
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
    /// process quitting (`quit`); a quit returns at once even while the holder keeps the lock (`acquireUntilReleased`).
    func waitForYield(context: AccountContext, holder: HolderRecord, quit: WakeSignal) async -> LeaseOutcome {
        let awake = OpenedClock.suspending(of: environment.time)
        let liveness = liveness
        let probe = environment.probe
        let readers = try? openReaders(context)
        let account = context.key
        let acquirer = FileLeaseAcquirer(modules: modules, process: environment.process, census: environment.resources)
        let role = environment.role.processRole
        let store = context.store
        let census = environment.resources
        let result = await withTrackedTaskGroup(in: environment.time.activity, of: BlockingAcquisition.self) { group in
            group.addTask("ownership.yield.lock") { await Self.acquireUntilReleased(acquirer: acquirer, store: store, role: role, census: census) }
            group.addTask("ownership.yield.escalation") {
                await Self.escalate(account: account, holder: holder, awake: awake, liveness: liveness, readers: readers, probe: probe)
                return .cancelled
            }
            group.addTask("ownership.yield.quit") {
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

    /// Waits for the lock as a child of a race: the blocking acquisition runs as abandonable work, so cancelling the
    /// child (the race was won by a quit) returns at once instead of waiting for the holder to let go, and a lease
    /// the thread obtains after that is released at once. The abandonable thread counts in `census`'s `tasks.abandoned`
    /// until it returns.
    static func acquireUntilReleased(
        acquirer: FileLeaseAcquirer, store: StoreLocation, role: ProcessRole, census: ResourceCensus
    ) async -> BlockingAcquisition {
        let outcome = await AbandonableWork.run(
            "ownership.lease.untilReleased",
            { () async -> BlockingAcquisition in
                do throws(OwnershipFailure) {
                    return .acquired(LeaseHolder(try await acquirer.acquire(store, as: role, wait: .untilReleased)))
                } catch {
                    return .failed(error)
                }
            },
            disposingLate: { late in
                if case .acquired(let holder) = late {
                    holder.release()
                }
            }, census: census)
        switch outcome {
        case .finished(let acquisition): return acquisition
        case .abandoned: return .cancelled
        }
    }

    /// Escalates by liveness until cancelled (the lock was obtained): polls the agent's yield liveness and the store's
    /// commit counter, and past the threshold confirms the holder and sends `SIGTERM` (backbone 3.3).
    static func escalate(
        account: AccountKey, holder: HolderRecord, awake: OpenedClock, liveness: any YieldLivenessSource, readers: ReaderPool?, probe: any HolderProbe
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

    /// Confirms the holder is this bundle's headless role and sends it `SIGTERM`; anything else is never signalled. A
    /// holder recorded as `host` (every `FabricHost` records that role, PN 4.4) is left to the probe as well: only the
    /// test host's probe can confirm one, and it names only an agent host the headless role.
    static func terminate(_ holder: HolderRecord, probe: any HolderProbe) async {
        guard case .recorded(let identity) = holder, identity.role == .agent || identity.role == .host else {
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
    static func commitSeq(_ readers: ReaderPool?) async -> Int64 {
        guard let readers else {
            return 0
        }
        return (try? await readers.read { snapshot throws(StoreFailure) in try snapshot.storeMeta().commitSeq.value }.value) ?? 0
    }

    /// What an acquisition failure means. A missing account directory is retried: the next attempt's stage check finds
    /// the logout that wiped it, or its custody check the missing store (EI 1.7), and each blocks with its own reason.
    /// A newer schema waits for another build and an uninitialised store for `accountsChanged` (PN 1.3.2); a store that
    /// could not be opened (`busy`, `io`, a full disk) is shown and tried again after the backoff (CR-W13-163).
    func refusal(_ failure: OwnershipFailure, account: AccountKey) async -> LeaseOutcome {
        switch failure {
        case .heldBy, .accountDirectoryMissing:
            return .retry
        case .schemaTooNew(let version):
            await environment.board.report(.problem(.storageUnavailable(.readOnly(version))), from: .ownership, account: account)
            return .refused(.until(.blocked(.acquisition(failure))))
        case .storeNotInitialized:
            return .refused(.until(.blocked(.acquisition(failure))))
        case .store(let store):
            if let problem = StorageProblem(store) {
                await environment.board.report(.problem(.storageUnavailable(problem)), from: .ownership, account: account)
            }
            return .refused(AttemptWait(reason: .blocked(.acquisition(failure)), cause: WaitCause(store: store)))
        }
    }
}
