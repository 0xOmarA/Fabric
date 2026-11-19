package import FabricCore
package import FabricE2EE
package import FabricNotify
package import FabricStore
package import FabricSync
package import FabricWork
internal import Synchronization
internal import os

/// The sync engine as a supervised loop (backbone 6.4): each run is a new `SyncEngine` over the lease's parts,
/// wired to the watchdog through the run's `LivenessReporter`; the stop switch is shared by every run, so a yield
/// requested while the watchdog restarts the loop still takes effect. The engine's typed exits become `LoopExit`s.
package struct SyncLoop: SupervisedLoop {
    /// `sync`.
    package static let name = LoopName("sync")

    /// Builds the engine's parts for one run.
    private let parts: @Sendable (LivenessReporter) -> SyncEngineParts
    /// The lease's stop.
    private let stop: SyncStopSwitch
    /// Where the reason a run stopped for is recorded.
    private let stops: SyncStops

    /// A loop over `parts`, stopped through `stop`, recording into `stops`.
    package init(parts: @escaping @Sendable (LivenessReporter) -> SyncEngineParts, stop: SyncStopSwitch, stops: SyncStops) {
        self.parts = parts
        self.stop = stop
        self.stops = stops
    }

    /// One engine run until its stop takes effect.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            let reason = try await SyncEngine(parts: parts(liveness), stop: stop).run()
            stops.record(reason)
        } catch {
            switch error {
            case .ownershipLost: throw .ownershipLost
            case .sessionEnded: throw .sessionEnded
            case .storageUnavailable(let failure): throw .storageUnavailable(failure)
            case .cancelled: return
            }
        }
    }
}

/// The sync loop's supervisor waits out a restart backoff on the lease's stop, so a yield or a quit requested after a
/// run exited (`sessionEnded` once the registry retired the account, say) ends the supervision at once.
extension SyncStopSwitch: SupervisionStop {}

/// How the lease's sync engine stopped, for the teardown.
package final class SyncStops: Sendable {
    /// The last stop's reason.
    private let last = Mutex(SyncStopRecord.running)
    /// Woken when a run stopped.
    private let stopped = WakeSignal()

    /// No stop yet.
    package init() {}

    /// Records that a run stopped for `reason`.
    func record(_ reason: SyncStopReason) {
        last.withLock { $0 = .stopped(reason) }
        stopped.notify()
    }

    /// The last record.
    package var current: SyncStopRecord {
        last.withLock { $0 }
    }
}

/// Whether the sync engine stopped.
package enum SyncStopRecord: Sendable, Equatable {
    /// Running (or never started).
    case running
    /// Stopped for this reason.
    case stopped(SyncStopReason)
}

/// The intent engine as a supervised loop: a new engine per run (an engine runs once).
package struct IntentLoop: SupervisedLoop {
    /// `intents`.
    package static let name = LoopName("intents")

    /// Builds one run's engine.
    private let engine: @Sendable () -> IntentEngine

    /// A loop over engines made by `engine`.
    package init(engine: @escaping @Sendable () -> IntentEngine) {
        self.engine = engine
    }

    /// Runs one engine until cancelled or ownership is lost.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await engine().run()
        } catch {
            throw .ownershipLost
        }
    }
}

/// The command importer as a supervised loop: imports on every wakeup (this process's submissions, other
/// processes' `commandsSubmitted`, the acquisition) and every 5 minutes (backbone 4.2).
package struct ImportLoop: SupervisedLoop {
    /// `commandImport`.
    package static let name = LoopName("commandImport")

    /// The importer.
    private let importer: CommandImporter
    /// The wakeups, one subscription per run.
    private let wakeups: TrackedFanOut<Void>

    /// A loop over `importer`, whose clocks run its safety net.
    package init(importer: CommandImporter, wakeups: TrackedFanOut<Void>) {
        self.importer = importer
        self.wakeups = wakeups
    }

    /// Imports until cancelled or ownership is lost.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let stream = wakeups.subscribe()
        do {
            _ = try await importer.importPending()
            liveness.progressed()
        } catch {
            throw LoopExit(error)
        }
        do {
            try await importer.run(wakeups: stream)
        } catch {
            throw .ownershipLost
        }
    }
}

/// The deferred-job drain as a supervised loop: drains on every wakeup (commits, the acquisition, the safety pass)
/// with the role's drain policy (backbone 10.3).
package struct DrainLoop: SupervisedLoop {
    /// `jobs`.
    package static let name = LoopName("jobs")

    /// Builds one run's drain.
    private let drain: @Sendable () -> JobDrain
    /// The wakeups, one subscription per run.
    private let wakeups: TrackedFanOut<Void>

    /// A loop over drains made by `drain`.
    package init(drain: @escaping @Sendable () -> JobDrain, wakeups: TrackedFanOut<Void>) {
        self.drain = drain
        self.wakeups = wakeups
    }

    /// Drains until cancelled or ownership is lost.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await drain().run(wakeups: wakeups.subscribe())
        } catch {
            throw .ownershipLost
        }
    }
}

/// The presentation reconciler as a supervised loop (PN 1.8.3): one reconciler per lease, its `run()` restarted
/// after a failure.
package struct ReconcilerLoop: SupervisedLoop {
    /// `poster`.
    package static let name = LoopName("poster")

    /// The lease's reconciler.
    private let reconciler: PresentationReconciler

    /// A loop over `reconciler`.
    package init(reconciler: PresentationReconciler) {
        self.reconciler = reconciler
    }

    /// Runs passes until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await reconciler.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// The fold of the write-ahead log after removals as a supervised loop (DC 16 "Removals leave the disk"): one per owner,
/// run for the lease; a new lease folds what the last one left marked.
package struct RemovalFoldLoop: SupervisedLoop {
    /// `removalFold`.
    package static let name = LoopName("removalFold")

    /// The lease's fold.
    private let fold: RemovalFold

    /// A loop over `fold`.
    package init(fold: RemovalFold) {
        self.fold = fold
    }

    /// Folds until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        liveness.progressed()
        do {
            try await fold.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// The ledger's deadline timer as a supervised loop (PN 1.3.5).
package struct LedgerDeadlinesLoop: SupervisedLoop {
    /// `ledgerDeadlines`.
    package static let name = LoopName("ledgerDeadlines")

    /// The lease's timer.
    private let deadlines: LedgerDeadlines

    /// A loop over `deadlines`.
    package init(deadlines: LedgerDeadlines) {
        self.deadlines = deadlines
    }

    /// Runs until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await deadlines.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// The verification flows' deadline timer as a supervised loop (EI 1.24, CR-W7-3): one per owned account, run for
/// the lease and cancelled when it ends.
package struct VerificationDeadlinesLoop: SupervisedLoop {
    /// `verificationDeadlines`.
    package static let name = LoopName("verificationDeadlines")

    /// The lease's timer.
    private let deadlines: VerificationDeadlines

    /// A loop over `deadlines`.
    package init(deadlines: VerificationDeadlines) {
        self.deadlines = deadlines
    }

    /// Runs until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await deadlines.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// The owner's timer that asks the account's other devices again for keys an earlier request did not bring
/// (`KeyRequestRetries`, EI 1.22), as a supervised loop: one per member owner, run for the lease and cancelled when it
/// ends; its pace is stored, so a restart neither repeats an ask nor restarts the steps.
package struct KeyRequestRetriesLoop: SupervisedLoop {
    /// `keyRequestRetries`.
    package static let name = LoopName("keyRequestRetries")

    /// The lease's timer.
    private let retries: KeyRequestRetries

    /// A loop over `retries`.
    package init(retries: KeyRequestRetries) {
        self.retries = retries
    }

    /// Runs until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await retries.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// The on-demand backup fetch's retry timer as a supervised loop (EI 1.27 "On-demand fetch"): one per member owner, run
/// for the lease and cancelled when it ends; a restart starts the pace anew, as a new lease does.
package struct BackupFetchRetriesLoop: SupervisedLoop {
    /// `backupFetchRetries`.
    package static let name = LoopName("backupFetchRetries")

    /// The lease's timer.
    private let retries: BackupFetchRetries

    /// A loop over `retries`.
    package init(retries: BackupFetchRetries) {
        self.retries = retries
    }

    /// Runs until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await retries.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// Backup key acquisition runs for a member lease, independently of its verification sheets.
struct BackupSecretAcquisitionLoop: SupervisedLoop {
    /// `backupSecretAcquisition`.
    static let name = LoopName("backupSecretAcquisition")

    /// The acquisition and its attempt count survive a restart of this loop.
    let acquisition: BackupSecretAcquisition

    /// Runs until the lease stops.
    func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await acquisition.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// The timer that asks again for device lists whose server failed (EI 1.14, C75) as a supervised loop: one per owner,
/// run for the lease and cancelled when it ends; a new lease asks every failing list at once.
package struct FailingListRetriesLoop: SupervisedLoop {
    /// `failingListRetries`.
    package static let name = LoopName("failingListRetries")

    /// The lease's timer.
    private let retries: FailingListRetries

    /// A loop over `retries`.
    package init(retries: FailingListRetries) {
        self.retries = retries
    }

    /// Runs until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        do {
            try await retries.run()
        } catch {
            throw LoopExit(error)
        }
    }
}

/// The bootstrap of a new stream as a supervised loop, app only (DC 6.5, backbone 10.3 `appOnly`): drains every
/// pending room at the lease's start and again after each committed skeleton, which may plan new rooms.
package struct BootstrapLoop: SupervisedLoop {
    /// `bootstrap`.
    package static let name = LoopName("bootstrap")

    /// Builds the job's parts for one run.
    private let parts: @Sendable (LivenessReporter) -> SyncEngineParts
    /// The lease's stop.
    private let stop: SyncStopSwitch
    /// The writer's change feed.
    private let feed: ChangeFeed

    /// A loop over `parts`.
    package init(parts: @escaping @Sendable (LivenessReporter) -> SyncEngineParts, stop: SyncStopSwitch, feed: ChangeFeed) {
        self.parts = parts
        self.stop = stop
        self.feed = feed
    }

    /// Drains, then drains again after each committed skeleton, until cancelled or stopped.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        let subscription = feed.subscribeToEveryCommit()
        try await drain(liveness)
        for await _ in subscription.wakeups {
            if case .stopping = stop.current {
                return
            }
            if subscription.drain().contains(where: Self.isSkeletonFinal) {
                try await drain(liveness)
            }
        }
    }

    /// Runs one bootstrap job until no pending room is left.
    private func drain(_ liveness: LivenessReporter) async throws(LoopExit) {
        do {
            _ = try await BootstrapJob(parts: parts(liveness), stop: stop).drain()
            liveness.progressed()
        } catch {
            switch error {
            case .ownershipLost: throw .ownershipLost
            case .sessionEnded: throw .sessionEnded
            case .storageUnavailable(let failure): throw .storageUnavailable(failure)
            case .cancelled: return
            }
        }
    }

    /// Whether a commit applied a skeleton's final segment.
    private static func isSkeletonFinal(_ record: CommitRecord) -> Bool {
        if case .syncBatch(_, .skeleton, .final, _) = record.origin {
            return true
        }
        return false
    }
}

/// The cleanup pass of the account's staged media as a supervised loop (DC 12.5): a pass after the lease's first import
/// pass, so what an earlier process left (a send cancelled just before a quit, a file staged by a process killed before
/// its inbox commit) goes at launch, then after every change to the outgoing work, and once a file nothing claimed is
/// an hour old; an idle account with no such file leaves no timer.
package struct StagedMediaSweepLoop: SupervisedLoop {
    /// `stagedMediaSweep`.
    package static let name = LoopName("stagedMediaSweep")

    /// The lease's sweep.
    private let sweep: StagedMediaSweep
    /// The lease's change feed.
    private let feed: ChangeFeed
    /// The importer's pass ends; generation 0 until the lease's first pass ended.
    private let imports: WakeSignal
    /// The clocks.
    private let time: TimeSource

    /// A loop over `sweep`, woken by `feed`, starting after the first of `imports`.
    package init(sweep: StagedMediaSweep, feed: ChangeFeed, imports: WakeSignal, time: TimeSource) {
        self.sweep = sweep
        self.feed = feed
        self.imports = imports
        self.time = time
    }

    /// Sweeps until cancelled.
    package func run(liveness: LivenessReporter) async throws(LoopExit) {
        liveness.progressed()
        await sweep.follow(feed: feed, firstImport: imports, since: 0, time: time)
    }
}
