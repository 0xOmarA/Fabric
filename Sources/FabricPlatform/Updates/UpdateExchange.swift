internal import FabricRuntime
internal import Foundation

/// The exchange and recovery engine. The fixture runtime can rehearse every journal transition without account data.
struct UpdateExchange: Sendable {
    typealias Probe = @Sendable (URL, UpdateBundle) async throws -> Void
    typealias Authorization = @Sendable (UpdateInstallJournal, () throws -> Void) throws -> Void

    let installation: UpdateInstallation
    let validator: any UpdateBundleValidating
    let runtime: any UpdateRuntime
    let probe: Probe
    let clock: UpdateClock

    func install(id: UUID, offer: UpdateOffer, manual: Bool, revalidate: @Sendable () async throws -> Void,
                 commit: Authorization) async throws {
        guard let coordinator = try installation.coordinate() else { throw UpdateProblem.busy }
        defer { withExtendedLifetime(coordinator) {} }
        if let previous = try installation.journal() {
            guard previous.phase == .aborted || previous.phase == .finished else { throw UpdateProblem.needsRepair }
        }
        guard await runtime.state().blocker(manual: manual) == nil else { throw UpdateProblem.busy }
        let old = try validator.validate(installation.target)
        let new = try validator.validate(installation.stagedApp(id))
        guard old.stamp != new.stamp, new.version == offer.version, new.version > old.version,
              new.build > old.build else { throw UpdateProblem.couldNotVerify }
        let oldNode = try UpdateNode(directory: installation.target)
        let newNode = try UpdateNode(directory: installation.stagedApp(id))
        let stageDirectory = try UpdateNode(directory: installation.stageDirectory(id))
        let preparation = try await runtime.prepare(id)
        var journal = UpdateInstallJournal(id: id, offer: offer.identity, old: old, new: new,
                                           oldNode: oldNode, newNode: newNode, stageDirectory: stageDirectory,
                                           coordinatorPID: ProcessInfo.processInfo.processIdentifier)
        try installation.saveIntent(preparation.intent, for: id)
        try installation.save(journal)
        do {
            let acknowledgements = try await withDeadline(seconds: 30) { try await runtime.drain(id) }
            guard acknowledgements.count == preparation.runningRoles.count,
                  Set(acknowledgements.map(\.role)) == preparation.runningRoles,
                  acknowledgements.allSatisfy({ $0.transaction == id && $0.stamp == old.stamp && $0.checkpointed }),
                  try await withDeadline(seconds: 30, operation: { await runtime.readyToExchange(id, manual: manual) }) else {
                throw UpdateProblem.busy
            }
            try await revalidate()
            guard !Task.isCancelled,
                  try await withDeadline(seconds: 30, operation: { await runtime.readyToExchange(id, manual: manual) }),
                  let gate = try installation.exclusive() else { throw UpdateProblem.busy }
            defer { withExtendedLifetime(gate) {} }
            guard try validator.validate(installation.target) == old, try validator.validate(installation.stagedApp(id)) == new
            else { throw UpdateProblem.couldNotVerify }

            journal.phase = .prepared
            try installation.save(journal)
            try commit(journal) {
                try installation.exchange(journal, forward: true)
            }
            journal.phase = .exchanged
            try installation.save(journal)
            journal = try await bootstrapOrRollBack(journal)
        } catch {
            // Only the observed identities decide whether the exchange has happened.
            if let saved = try installation.journal(), saved.phase == .draining || saved.phase == .prepared,
               try layout(saved) == .original {
                journal = saved
                journal.phase = .aborted
                try installation.save(journal)
                try await runtime.resume(preparation.intent, expecting: journal.old.stamp)
            }
            throw error
        }
        try await resumeAndFinish(journal)
    }

    /// Called by an authorized role after the old coordinator's kernel lock has been released.
    func recover() async throws {
        guard let coordinator = try installation.coordinate() else { throw UpdateProblem.busy }
        defer { withExtendedLifetime(coordinator) {} }
        guard var journal = try installation.journal(), journal.phase != .finished, journal.phase != .aborted else { return }
        journal.coordinatorPID = ProcessInfo.processInfo.processIdentifier
        try installation.save(journal)
        if journal.phase != .dataMayOpen {
            guard let gate = try installation.exclusive() else { throw UpdateProblem.busy }
            journal = try await recoverBeforeData(journal)
            withExtendedLifetime(gate) {}
        }
        try await resumeAndFinish(journal)
    }

    private enum Layout {
        case original
        case swapped
        case unexpected
    }

    private func layout(_ journal: UpdateInstallJournal) throws -> Layout {
        guard let target = try? validator.validate(installation.target),
              let targetNode = try? UpdateNode(directory: installation.target),
              let stage = try? validator.validate(installation.stagedApp(journal.id)),
              let stageNode = try? UpdateNode(directory: installation.stagedApp(journal.id))
        else { return .unexpected }
        if target == journal.old, targetNode == journal.oldNode, stage == journal.new, stageNode == journal.newNode { return .original }
        if target == journal.new, targetNode == journal.newNode, stage == journal.old, stageNode == journal.oldNode { return .swapped }
        return .unexpected
    }

    private func recoverBeforeData(_ saved: UpdateInstallJournal) async throws -> UpdateInstallJournal {
        var journal = saved
        guard journal.phase != .repair else { throw UpdateProblem.needsRepair }
        switch (journal.phase, try layout(journal)) {
        case (.draining, .original), (.prepared, .original), (.rollingBack, .original):
            journal.phase = .aborted
            try installation.save(journal)
            return journal
        case (.prepared, .swapped), (.exchanged, .swapped):
            return try await bootstrapOrRollBack(journal)
        case (.rollingBack, .swapped):
            return try rollBack(journal)
        default:
            journal.phase = .repair
            try installation.save(journal)
            throw UpdateProblem.needsRepair
        }
    }

    private func bootstrapOrRollBack(_ saved: UpdateInstallJournal) async throws -> UpdateInstallJournal {
        var journal = saved
        guard try layout(journal) == .swapped else {
            journal.phase = .repair
            try installation.save(journal)
            throw UpdateProblem.needsRepair
        }
        let expected = journal.new
        do {
            try await withDeadline(seconds: 30) { try await probe(installation.target, expected) }
        } catch {
            return try rollBack(journal)
        }
        // If this write or its directory sync fails, an observing recovery decides from the on-disk journal.
        journal.phase = .dataMayOpen
        try installation.save(journal)
        return journal
    }

    private func rollBack(_ saved: UpdateInstallJournal) throws -> UpdateInstallJournal {
        var journal = saved
        guard journal.phase != .dataMayOpen, journal.phase != .finished, try layout(journal) == .swapped else {
            throw UpdateProblem.needsRepair
        }
        journal.phase = .rollingBack
        try installation.save(journal)
        try installation.exchange(journal, forward: false)
        journal.phase = .aborted
        try installation.save(journal)
        return journal
    }

    private func resumeAndFinish(_ saved: UpdateInstallJournal) async throws {
        var journal = saved
        let intent = try installation.intent(for: journal.id)
        switch journal.phase {
        case .aborted:
            try await runtime.resume(intent, expecting: journal.old.stamp)
            throw UpdateProblem.couldNotVerify
        case .dataMayOpen:
            guard try validator.validate(installation.target) == journal.new,
                  try UpdateNode(directory: installation.target) == journal.newNode else { throw UpdateProblem.needsRepair }
            try await runtime.resume(intent, expecting: journal.new.stamp)
            journal.phase = .finished
            try installation.save(journal)
        default:
            throw UpdateProblem.needsRepair
        }
        if let oldAtStage = try? UpdateNode(directory: installation.stagedApp(journal.id)), oldAtStage == journal.oldNode {
            try? FileManager.default.removeItem(at: installation.stageDirectory(journal.id))
        }
    }

    private func withDeadline<T: Sendable>(seconds: Int, operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                let bounded = await AbandonableWork.run("softwareUpdates.phase", {
                    do { return Result<T, any Error>.success(try await operation()) }
                    catch { return .failure(error) }
                }, disposingLate: { _ in })
                switch bounded {
                case .finished(let value): return try value.get()
                case .abandoned: throw CancellationError()
                }
            }
            group.addTask {
                try await clock.sleep(.seconds(seconds))
                throw UpdateProblem.busy
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw UpdateProblem.busy }
            return result
        }
    }
}
