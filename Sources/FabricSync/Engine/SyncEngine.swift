package import FabricCore
internal import FabricAPI
internal import FabricE2EE
internal import FabricJSON
package import FabricStore
internal import Foundation
internal import os

/// The owner-only loop that advances the acknowledging stream (DC 6.3, 6.4; backbone 2.2, 2.6; Law 1, Law 15).
///
/// One iteration: read `sync_position` in a reader snapshot (never cached across commits); build the request (the
/// skeleton of a new stream, or an incremental request from the stored `since`, a long poll or a computed request);
/// issue it on the coordinator's sync lane while forwarding its received bytes as liveness; index the body (pass 1)
/// and apply its units in order, one fenced transaction each, the position only in the final one, under the parts'
/// activity assertion (PN 1.2.4: the agent is never napped inside a batch); then decide what
/// follows. A stale response (`positionMoved`) is dropped and the position read again; every failure maps to a
/// retry, a wait or a continuity loss (DC 6.3 table, `FailurePolicy`); the only exits are typed.
///
/// Stops follow `SyncStopSwitch`: a yield finishes a response that is receiving bytes and cancels one that has
/// none; `terminating`, `loggingOut` and `fenced` cancel the request and stop at the next unit boundary. Created only
/// with the account's writer, which proves ownership (backbone 3.4). FabricRuntime runs it as a supervised child of
/// the account runtime and maps its exits to `LoopExit` (backbone 6.4).
///
/// ```swift
/// let engine = SyncEngine(parts: parts, stop: stop)
/// let reason = try await engine.run()      // returns when the stop takes effect
/// ```
package actor SyncEngine {
    /// The engine's dependencies.
    let parts: SyncEngineParts
    /// The stop the runtime sets.
    let stop: SyncStopSwitch
    /// Applies units.
    let applier: BatchApplier
    /// The injected continuous clock, opened when the engine was made (backbone 3.7).
    let clock: OpenedClock
    /// The live filter's digest.
    let liveDigest: [UInt8]
    /// The request timing state.
    var timing: RequestTiming
    /// The failure counters.
    var failures = FailurePolicy()
    /// How many of the runtime's retry requests (`SyncStopSwitch.retrySoon()`) the failure counters have taken.
    var retriesSeen: Int
    /// The last response this engine instance received, for observation windows (backbone 2.3).
    var lastReceipt: ObservedReceipt?
    /// Consecutive immediate non-advancing responses to long polls (DC 6.3 step 6).
    var nonAdvancing = 0
    /// The health this run last reported; nothing at first, so the run's first answer reports `healthy` and an
    /// observer that outlives runs (the lease's watchdog and `AccountFreshness`, FabricRuntime) drops what an earlier
    /// run reported (CR-W13-164).
    var reportedHealth = HealthReport.unreported
    /// The freshness last reported.
    var reportedFreshness = FreshnessReport.unreported

    /// An engine over `parts`, stopped through `stop`.
    package init(parts: SyncEngineParts, stop: SyncStopSwitch) {
        self.parts = parts
        self.stop = stop
        applier = BatchApplier(
            account: parts.user, crypto: parts.crypto, verification: parts.verification, kinds: parts.kinds, acceptance: parts.directAcceptance)
        clock = OpenedClock.continuous(of: parts.time)
        timing = RequestTiming(parts.timing)
        liveDigest = SyncFilter.live(parts.role).digest
        retriesSeen = stop.retryRequests
    }

    /// Runs until a stop takes effect, returning its reason; throws only the typed exits.
    package func run() async throws(SyncEngineFailure) -> SyncStopReason {
        while true {
            if case .stopping(let reason) = stop.current {
                return reason
            }
            guard !Task.isCancelled else {
                throw .cancelled
            }
            let snapshot: PositionSnapshot
            do {
                snapshot = try await readPosition()
            } catch {
                try await follow(failures.storage(error, jitter: parts.jitter.next()), plan: nil)
                continue
            }
            if case .stored(let record) = snapshot.position, case .streaming = record.phase, record.filterDigest != liveDigest {
                try await loseContinuity(.filterChanged)
                continue
            }
            reportStored(snapshot.stream)
            let plan = timing.plan(
                snapshot.position, lifecycle: snapshot.lifecycle, role: parts.role, chosen: snapshot.presence, attendance: parts.attendance.now(),
                issuedAt: snapshot.commit)
            parts.observer.activity(.polling(plan.phase))
            switch await issue(plan) {
            case .stopped(let reason):
                return reason
            case .failed(let failure, let elapsed, let receivedBytes):
                parts.observer.progressed(.requestCompleted)
                takeRetryRequests()
                try await follow(failures.network(failure, plan: plan, elapsed: elapsed, receivedBytes: receivedBytes, jitter: parts.jitter.next()), plan: plan)
            case .received(let received, let elapsed):
                parts.observer.progressed(.requestCompleted)
                let held = parts.activity.begin(.syncBatch)
                let applied = await apply(received, plan: plan, elapsed: elapsed, commitAtIssue: snapshot.commit, stored: snapshot.receipt)
                held.end()
                switch applied {
                case .applied:
                    failures.succeeded()
                    report(health: .healthy)
                    timing.answered()
                    try await guardNonAdvancing()
                case .stopped(let reason):
                    return reason
                case .failed(let decision):
                    try await follow(decision, plan: plan)
                }
            }
        }
    }

    /// Carries out a failure decision; returns once the next request may be planned.
    func follow(_ decision: FailureDecision, plan: RequestPlan?) async throws(SyncEngineFailure) {
        switch decision {
        case .retryNow(.connectivityRegained):
            timing.connectivityRegained()
        case .retryNow(.firstByteTimedOut):
            if let plan {
                timing.firstByteTimedOut(plan)
            }
        case .retryNow(.cancelled), .reread:
            break
        case .backoff(let delay, let cause, let blocker, let health):
            if let health {
                report(health: health)
            }
            if case .offline = blocker {
                report(freshness: .offline)
            }
            parts.observer.activity(blocker.map(SyncActivity.blocked) ?? .backingOff(cause))
            if case .failure(.connectivity) = cause {
                try await waitUnlessRetried(delay)
            } else {
                try await wait(delay)
            }
        case .continuityLoss:
            try await loseContinuity(.positionRejected)
        case .exit(let failure):
            throw failure
        }
    }

    /// Runs the continuity-loss procedure in one fenced transaction (DC 6.8).
    func loseContinuity(_ cause: ContinuityLossCause) async throws(SyncEngineFailure) {
        let loss = ContinuityLoss(crypto: parts.crypto)
        do {
            _ = try await parts.writer.write(
                .job(JobName("sync.continuityLoss"), TraceID.random()), context: parts.currentContext()
            ) { txn throws(StoreFailure) in
                try loss.apply(cause, in: &txn)
            }
        } catch {
            try await follow(failures.storage(error, jitter: parts.jitter.next()), plan: nil)
        }
    }

    /// The non-advancing guard (DC 6.3 step 6): from the third consecutive long poll that returned in under a second
    /// with no data and the same `next_batch`, wait 1 s doubling to 60 s; reset when the position advances or a poll
    /// actually waits.
    private func guardNonAdvancing() async throws(SyncEngineFailure) {
        guard nonAdvancing >= 3 else {
            return
        }
        let exponent = min(nonAdvancing - 3, 6)
        let delay = min(Duration.seconds(Int64(1) << exponent), .seconds(60))
        parts.observer.activity(.backingOff(.nonAdvancing(consecutive: nonAdvancing)))
        try await wait(delay)
    }

    /// Waits `delay` on the injected clock, or until a stop is requested.
    func wait(_ delay: Duration) async throws(SyncEngineFailure) {
        if case .cancelled = await stop.sleep(for: delay, on: clock), Task.isCancelled {
            throw .cancelled
        }
    }

    /// Waits a pause after connection failures on the injected clock, until a stop is requested, or until the runtime asks
    /// for a retry (the path returned or changed, the Mac woke, the person acted) that the failure counters admit: then
    /// the next request goes at once and the connection streak starts again. A request they do not admit, within a
    /// minute of the last admitted one, leaves the pause running.
    func waitUnlessRetried(_ delay: Duration) async throws(SyncEngineFailure) {
        let deadline = clock.now.advanced(by: delay)
        while true {
            switch await stop.sleep(until: deadline, on: clock, retriesAfter: retriesSeen) {
            case .deadline:
                return
            case .cancelled:
                if Task.isCancelled {
                    throw .cancelled
                }
                return
            case .signalled:
                if case .stopping = stop.current {
                    return
                }
                if takeRetryRequests() {
                    return
                }
            }
        }
    }

    /// Gives the failure counters the runtime's retry requests made since they last took them; returns whether they
    /// admitted one.
    @discardableResult
    func takeRetryRequests() -> Bool {
        let requested = stop.retryRequests
        guard requested != retriesSeen else {
            return false
        }
        retriesSeen = requested
        return failures.retryRequested(at: clock.elapsed())
    }

    /// The stored position, the store's lifecycle and commit, and the user's presence choice, read in one snapshot.
    private func readPosition() async throws(StoreFailure) -> PositionSnapshot {
        let read = try await parts.readers.read { snapshot throws(StoreFailure) in
            PositionRead(
                position: try snapshot.streamPosition(), lifecycle: try snapshot.storeMeta().lifecycle, presence: try PresenceOutbox.chosen(in: snapshot))
        }
        return PositionSnapshot(
            position: read.value.position, lifecycle: read.value.lifecycle, presence: read.value.presence, commit: read.version.commitSeq)
    }

    /// Reports `health` when this run has not reported it last: once per change within a run, and the first value of
    /// every run whatever an earlier run reported. Before CR-W13-164 a run started as if it had reported `healthy`, so
    /// a run after one that ended with a problem (a watchdog restart, a loop restarted after `sessionEnded` or
    /// `storageUnavailable`) never said it was healthy: after the server's trouble (then `serverUnreachable`) the lease
    /// kept the stream `offline`, and after `unreadableResponses` the watchdog kept `serverResponsesUnreadable`, while
    /// sync worked.
    func report(health: SyncHealth) {
        guard reportedHealth != .reported(health) else {
            return
        }
        reportedHealth = .reported(health)
        parts.observer.health(health)
    }

    /// Reports what the store shows before a request (DC 6.3): `neverLoaded` at every request until the skeleton's final
    /// segment commits, and for a loaded store, before this run reported anything, `catchingUp` since the snapshot's
    /// commit, because a new run (an acquisition, or the watchdog's restart of a silent loop) has not yet heard from the
    /// server and the stored position may be stale (STARTUP-06). The first applied response reports `live`.
    private func reportStored(_ stream: StoredStream) {
        switch (stream, reportedFreshness) {
        case (.neverLoaded, _), (.loaded, .unreported): report(freshness: stream.freshness)
        case (.loaded, .reported): break
        }
    }

    /// Reports `freshness` when it changed.
    func report(freshness: StreamFreshness) {
        guard reportedFreshness != .reported(freshness) else {
            return
        }
        reportedFreshness = .reported(freshness)
        parts.observer.freshness(freshness)
    }
}

/// The last response an engine instance received.
struct ObservedReceipt: Sendable {
    /// Its `next_batch`.
    let token: SyncToken
    /// When it was received.
    let at: ContinuousClock.Instant
}

/// Whether a run reported its health yet.
enum HealthReport: Equatable {
    /// Nothing reported yet this run.
    case unreported
    /// The value last reported.
    case reported(SyncHealth)
}

/// Whether a freshness was reported yet.
enum FreshnessReport: Equatable {
    /// Nothing reported yet.
    case unreported
    /// The value last reported.
    case reported(StreamFreshness)
}

/// One snapshot's reading of the position.
struct PositionSnapshot {
    /// The stored position.
    let position: StoredStreamPosition
    /// The store's lifecycle.
    let lifecycle: StoreLifecycle
    /// The presence the user chose, which the request sends as `set_presence` in the app.
    let presence: OwnPresence
    /// The snapshot's commit, which a request issued now records.
    let commit: CommitSeq

    /// The machine receipt stored with the position's token: where the next response's observation window starts
    /// when this engine instance did not receive the response that produced the token.
    var receipt: ReceiptStamp {
        switch position {
        case .stored(let record): record.receipt
        case .notStarted: .unstamped
        }
    }

    /// What the snapshot alone shows of the stream.
    var stream: StoredStream {
        StoredStream(position: position, lifecycle: lifecycle, commit: commit)
    }
}

/// What the snapshot read returns.
private struct PositionRead: Sendable {
    /// The stored position.
    let position: StoredStreamPosition
    /// The lifecycle.
    let lifecycle: StoreLifecycle
    /// The presence the user chose.
    let presence: OwnPresence
}
