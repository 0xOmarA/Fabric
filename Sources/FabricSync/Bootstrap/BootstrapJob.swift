package import FabricCore
internal import FabricAPI
internal import FabricWork
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import os

/// The bootstrap of a new stream (DC 6.5): after the skeleton, the app fetches every joined room's complete state, its
/// latest events and its receipts with one request without `since` (`BootstrapChunk`: the rooms still pending, named
/// when they are few), applying the answer room by room, most active first, with the stream's applier in bounded units.
///
/// - One identical request until it is answered: a chunk that failed for a reason outside it (no answer within the
///   deadline, a gateway's 504, a lost connection, a 5xx of the server's availability) is asked again unchanged after
///   the maintenance backoff, the same rooms, filter and `set_presence`, so a server that finished the first computation
///   late answers the repeat from its cache instead of starting again; only the client's first-byte deadline grows
///   (`TimeoutProfile.computed(attempt:)`). After `slowServerLimit` such tries in a row without an answer the job
///   reports `SnapshotStanding.serverSlow`, waits a long pause (`slowServerPause`, doubling up to
///   `longestSlowServerPause`; a retry request of the runtime ends it early) and asks again, for as long as it runs:
///   meanwhile the list works from the skeleton and the history sync and an opened room read `/messages`. It never
///   leaves its rooms pending for the rest of the run (the owner's report of 2026-11-22: after half an hour some
///   conversations had still not loaded, and only a restart helped).
///
/// - Only `since` acknowledges: chunk requests carry none, their `next_batch` is discarded and their to-device,
///   device-list and global account-data sections are ignored (D1, C19, C55).
/// - Stream wins per key: a state key the stream wrote after the chunk was requested keeps the stream's value; other
///   keys take the snapshot, and non-member keys absent from the complete snapshot are deleted (C85, C49).
/// - Timeline by overlap only: chunk events merge only where they overlap events already in main (C21, C45).
/// - Resumable and bounded: a chunk is applied in the stream's units, each a transaction, a room's plan row `done`
///   in its final part; a body above 4 MiB spills to `bootstrap.json`. A kill, an acquisition or a missing file
///   re-runs the chunk from `pending`: rows in flight return to pending when a job starts (C82, STARTUP-01).
/// - Cancelled as a kill: a cancelled job stops where a killed process would, writing nothing before its first
///   commit and no unit after the one that committed, so its rooms resume from `pending` in the next job instead of
///   the cancelled one applying the rest of its chunk unasked.
///
/// A chunk spans several transactions over one in-memory cursor, which is why the job is a loop of its own (like the
/// sync engine) rather than a `DeferredJob` whose chunk is one commit: it sees each unit's commit succeed or fail and
/// restarts the chunk on a failure instead of skipping a unit. The runtime runs it in the app only (`appOnly`), never
/// in the agent; the agent can own and stream a store whose rooms are only at `summaryTypes` coverage.
///
/// ```swift
/// let job = BootstrapJob(parts: parts, stop: stop)
/// let report = try await job.drain()     // until no pending row is left
/// ```
package actor BootstrapJob {
    /// The account's writer, readers, coordinator and EI's ingest.
    private let parts: SyncEngineParts
    /// The stop the runtime sets.
    private let stop: SyncStopSwitch
    /// The applier shared with the stream.
    private let applier: BatchApplier
    /// The injected continuous clock, opened when the job was made (backbone 3.7).
    private let clock: OpenedClock
    /// Whether this instance returned rows left in flight by an earlier process to pending.
    private var resetDone = false
    /// Consecutive first-byte timeouts of chunk requests.
    private var attempt = 0
    /// Consecutive failed chunks, for the maintenance backoff.
    private var failures = 0
    /// How many of the runtime's retry requests (`SyncStopSwitch.retrySoon()`) the job has taken.
    private var retriesSeen: Int
    /// The retry requests that ended a pause and started `failures` again, at most one a minute.
    private var resets = RecoveryResets()
    /// Consecutive tries of the chunk the server did not answer in time (`ChunkFailure.unanswered`).
    private var unanswered = 0
    /// The chunk to ask again, unchanged, after a failure outside it.
    private var retrying: PlannedChunk?

    /// Tries of one chunk the server may leave unanswered in a row before the job reports a slow server and pauses:
    /// with first-byte deadlines of 120, 240, 480 and 900 s, about half an hour of asking.
    package static let slowServerLimit = 4
    /// The first pause after `slowServerLimit` unanswered tries.
    package static let slowServerPause = Duration.seconds(600)
    /// The longest pause between rounds of tries of a slow server.
    package static let longestSlowServerPause = Duration.seconds(3_600)

    /// A job over `parts`, stopped through `stop`.
    package init(parts: SyncEngineParts, stop: SyncStopSwitch) {
        self.parts = parts
        self.stop = stop
        applier = BatchApplier(
            account: parts.user, crypto: parts.crypto, verification: parts.verification, kinds: parts.kinds, acceptance: parts.directAcceptance)
        clock = OpenedClock.continuous(of: parts.time)
        retriesSeen = stop.retryRequests
    }

    /// Runs chunks until no pending room is left (or a stop or a typed exit), returning what it applied. A task
    /// cancelled before the drain begins throws `.cancelled` without a commit.
    package func drain() async throws(SyncEngineFailure) -> BootstrapReport {
        var report = BootstrapReport()
        guard !Task.isCancelled else {
            throw .cancelled
        }
        if !resetDone {
            try await write(JobName("bootstrap"), TraceID.random()) { txn throws(StoreFailure) in try BootstrapPlanStore.resetInFlight(in: &txn) }
            resetDone = true
        }
        while true {
            if case .stopping = stop.current {
                return report
            }
            guard !Task.isCancelled else {
                throw .cancelled
            }
            guard let next = try await nextChunk() else {
                return report
            }
            switch await run(next) {
            case .applied(let rooms):
                parts.observer.bootstrap(.fetching)
                failures = 0
                attempt = 0
                unanswered = 0
                retrying = nil
                report.chunks += 1
                report.rooms += rooms
            case .restart:
                retrying = nil
                report.restarts += 1
            case .failed(let failure, let kind):
                failures += 1
                report.failedChunks += 1
                switch kind {
                case .unanswered:
                    unanswered += 1
                    retrying = next
                case .outside:
                    unanswered = 0
                    retrying = next
                case .charged:
                    unanswered = 0
                    retrying = nil
                }
                if unanswered >= Self.slowServerLimit {
                    parts.observer.bootstrap(.serverSlow)
                    report.slowServerPauses += 1
                    unanswered = 0
                    try await pauseForSlowServer(report.slowServerPauses)
                    continue
                }
                try await backoff(after: failure)
            case .stopped:
                return report
            case .cancelled:
                throw .cancelled
            }
        }
    }

    /// The next chunk, or `nil` when no room is pending or the store has no stream yet: the chunk that failed outside
    /// itself, unchanged, while the stream's epoch is the one it was planned in, else every pending room.
    private func nextChunk() async throws(SyncEngineFailure) -> PlannedChunk? {
        do {
            let read = try await parts.readers.read { snapshot throws(StoreFailure) -> ChunkRead in
                ChunkRead(
                    lifecycle: try snapshot.storeMeta().lifecycle, position: try snapshot.streamPosition(),
                    pending: try BootstrapPlanStore.pending(limit: Int(Int32.max), in: snapshot),
                    presence: try PresenceOutbox.chosen(in: snapshot))
            }
            guard read.value.lifecycle == .initialized else {
                return nil
            }
            if let retrying, retrying.epoch == read.value.position.planned.epoch {
                return retrying
            }
            retrying = nil
            let chunk = BootstrapChunk(choosingFrom: read.value.pending)
            guard !chunk.rooms.isEmpty else {
                return nil
            }
            return PlannedChunk(
                chunk: chunk, issuedAt: read.version.commitSeq, epoch: read.value.position.planned.epoch,
                presence: RequestTiming.setPresence(role: parts.role, chosen: read.value.presence, attendance: parts.attendance.now()))
        } catch {
            throw Self.exit(for: error) ?? .storageUnavailable(error)
        }
    }

    /// Fetches and applies one chunk.
    private func run(_ planned: PlannedChunk) async -> ChunkResult {
        let trace = TraceID.random()
        let spill = BootstrapSpill(paths: parts.store.paths, threshold: parts.bootstrapSpill)
        defer { spill.delete() }
        do {
            try await write(JobName("bootstrap"), trace) { txn throws(StoreFailure) in try BootstrapPlanStore.markInFlight(planned.chunk.rooms, in: &txn) }
        } catch {
            return .failed(.classified(.storageTransient), .outside)
        }
        switch await fetch(planned, spill: spill, trace: trace) {
        case .body(let body):
            return await apply(body, planned: planned, trace: trace)
        case .ended(let result):
            return result
        }
    }

    /// Asks for the chunk and returns its body to apply: in memory up to the spill threshold, else the spill file,
    /// the answer's bytes in memory released when this returns, so the apply never holds them beside the file.
    private func fetch(_ planned: PlannedChunk, spill: BootstrapSpill, trace: TraceID) async -> FetchedChunk {
        let received: Received<RawResponseBody>
        do {
            received = try await parts.sender.send(
                BootstrapSyncRequest(chunk: planned.chunk, presence: planned.presence, attempt: attempt), scope: .account(parts.store.account),
                options: SendOptions(priority: .maintenance, trace: trace))
        } catch {
            if case .cancelled = error, case .stopping = stop.current {
                await returnToPending(planned)
                return .ended(.stopped)
            }
            let kind: ChunkFailure
            switch BootstrapAttemptCharge(error) {
            case .spent:
                await returnFailed(planned)
                kind = .charged
            case .spared:
                await returnToPending(planned)
                kind = ChunkFailure.unanswered(error) ? .unanswered : .outside
            }
            if case .connectivity(.lostAfterSend) = error {
                attempt = min(attempt + 1, 16)
            }
            return .ended(.failed(.classified(error.failureClass ?? .outcomeUnknown), kind))
        }
        do {
            return .body(try spill.body(for: received.value.body))
        } catch {
            await returnToPending(planned)
            return .ended(.failed(.classified(.protocolViolation), .outside))
        }
    }

    /// Applies a chunk's response unit by unit. A stop that does not finish a flowing response, or the task's
    /// cancellation, ends it before the next unit, as a kill between units would: the units already committed stay
    /// (their rooms are done), and the rest of the chunk returns to pending.
    private func apply(_ body: JSONBody, planned: PlannedChunk, trace: TraceID) async -> ChunkResult {
        var cursor: SegmentCursor
        do {
            let reader = try JSONStreamReader(body: body, layout: parts.budget.streamLayout)
            let filter = planned.chunk.filter
            let frame = ResponseFrame(
                continuity: .initial(previous: nil), scope: .complete(filter.completeSelection), timelineLimit: try filter.timelineLimit(),
                account: parts.user, ordering: .chosen(planned.chunk.rooms), budget: parts.budget)
            cursor = try SegmentCursor(reader: reader, frame: frame, head: .discard, census: parts.census)
        } catch {
            await returnFailed(planned)
            return .failed(.classified(.protocolViolation), .charged)
        }
        let delivery = ApplyDelivery.bootstrap(BootstrapResponse(issuedAt: planned.issuedAt, epoch: planned.epoch, trace: trace))
        var ledger = ResponseLedger()
        let applier = self.applier
        while true {
            let next: SyncUnit?
            do {
                next = try cursor.next()
            } catch {
                await returnToPending(planned)
                return .restart
            }
            guard let unit = next else {
                break
            }
            if case .stopping(let reason) = stop.current, !reason.finishesFlowingResponse {
                await returnToPending(planned)
                return .stopped
            }
            guard !Task.isCancelled else {
                await returnToPending(planned)
                return .cancelled
            }
            let current = ledger
            let watch = Stopwatch.start()
            do {
                let outcome = try await write(JobName("bootstrap"), trace) { txn throws(StoreFailure) in
                    try applier.apply(unit, delivery: delivery, ledger: current, prepared: .none, in: &txn)
                }
                ledger = outcome.ledger
                outcome.malformedTimeline.report(trace: trace, to: parts.observer, log: parts.log)
            } catch {
                await returnToPending(planned)
                return .failed(Self.jobFailure(error), .outside)
            }
            parts.observer.progressed(.segmentCommitted(index: unit.index, transaction: watch.elapsed().reported))
        }
        let unmentioned = planned.chunk.rooms.filter { !ledger.finishedRooms.contains($0) }
        do {
            try await write(JobName("bootstrap"), trace) { txn throws(StoreFailure) in
                for room in unmentioned {
                    try BootstrapPlanStore.markDone(room, in: &txn)
                }
            }
        } catch {
            return .failed(Self.jobFailure(error), .outside)
        }
        return .applied(planned.chunk.rooms.count)
    }

    /// Returns an interrupted chunk's rows to pending, or a failed one's whose cause lies outside the chunk (the
    /// network, the server's availability, the session, storage, a vanished spill file), spending no attempt (best effort: the next job start does it anyway).
    private func returnToPending(_ planned: PlannedChunk) async {
        _ = try? await write(JobName("bootstrap"), TraceID.random()) { txn throws(StoreFailure) in try BootstrapPlanStore.resetInFlight(in: &txn) }
    }

    /// Returns the rows of a chunk the server answered with a failure (`BootstrapAttemptCharge.spent`) or whose
    /// response could not be read to pending, each spending an attempt, so a chunk that never succeeds leaves its
    /// rooms to the stream and repair after `BootstrapPlanStore.attemptLimit` tries instead of holding the job in a
    /// loop (best effort: an uncounted reset at the next job start is safe).
    private func returnFailed(_ planned: PlannedChunk) async {
        _ = try? await write(JobName("bootstrap"), TraceID.random()) { txn throws(StoreFailure) in
            for room in planned.chunk.rooms {
                try BootstrapPlanStore.markFailed(room, in: &txn)
            }
        }
    }

    /// Waits out the maintenance backoff after a failed chunk (up to an hour), until a stop, or until a retry request of
    /// the runtime (the path returned or changed, the Mac woke, the person acted) that the job admits, at most one a
    /// minute (`RecoveryResets`): then the chunk is asked again at once and the count of failed chunks starts again, so
    /// a failure that follows waits the first step of the pace.
    private func backoff(after failure: JobFailure) async throws(SyncEngineFailure) {
        guard case .classified(let failureClass) = failure else {
            return
        }
        if let exit = Self.exit(for: failureClass) {
            throw exit
        }
        let attempt = (try? RetryAttempt(max(failures, 1))) ?? .first
        let delay = RetryPolicy.backoff(profile: .maintenance, attempt: attempt, jitter: parts.jitter.next())
        let deadline = clock.now.advanced(by: delay)
        while case .signalled = await stop.sleep(until: deadline, on: clock, retriesAfter: retriesSeen) {
            if case .stopping = stop.current {
                return
            }
            let requested = stop.retryRequests
            retriesSeen = requested
            if resets.admit(at: clock.elapsed()) {
                failures = 0
                return
            }
        }
    }

    /// The pause after the `pauses`-th round of unanswered tries: `slowServerPause` doubling up to
    /// `longestSlowServerPause`. A retry request of the runtime (connectivity back, the person's Retry) ends it early.
    private func pauseForSlowServer(_ pauses: Int) async throws(SyncEngineFailure) {
        let doublings = min(max(pauses - 1, 0), 8)
        let pause = min(Self.slowServerPause * (1 << doublings), Self.longestSlowServerPause)
        let deadline = clock.now.advanced(by: pause)
        if case .signalled = await stop.sleep(until: deadline, on: clock, retriesAfter: retriesSeen) {
            retriesSeen = stop.retryRequests
        }
    }

    /// One fenced write of the job.
    private func write<Value: Sendable>(
        _ job: JobName, _ trace: TraceID, _ body: @Sendable (inout WriteTransaction) throws(StoreFailure) -> Value
    ) async throws(SyncEngineFailure) -> Value {
        do {
            return try await parts.writer.write(.job(job, trace), context: parts.currentContext(), body).value
        } catch {
            throw Self.exit(for: error) ?? .storageUnavailable(error)
        }
    }

    /// The typed exit a storage failure means, if any.
    private static func exit(for failure: StoreFailure) -> SyncEngineFailure? {
        exit(for: failure.failureClass(under: .salvageReadOnly)).map { exit in
            switch exit {
            case .storageUnavailable: .storageUnavailable(failure)
            case .ownershipLost, .sessionEnded, .cancelled: exit
            }
        }
    }

    /// The typed exit a failure class means, if any.
    private static func exit(for failure: FailureClass) -> SyncEngineFailure? {
        switch failure {
        case .ownershipLost: .ownershipLost
        case .sessionEnded: .sessionEnded
        case .storageFatal: .storageUnavailable(.corrupt)
        default: nil
        }
    }

    /// A chunk failure from a job write's exit.
    private static func jobFailure(_ exit: SyncEngineFailure) -> JobFailure {
        switch exit {
        case .ownershipLost: .classified(.ownershipLost)
        case .sessionEnded: .classified(.sessionEnded)
        case .storageUnavailable(let failure): .classified(failure.failureClass(under: .salvageReadOnly))
        case .cancelled: .classified(.localFault)
        }
    }
}

/// What a drain applied.
package struct BootstrapReport: Sendable, Equatable {
    /// Chunks applied.
    package var chunks = 0
    /// Rooms whose chunk was applied.
    package var rooms = 0
    /// Chunks re-run from `pending` because their spill file vanished.
    package var restarts = 0
    /// Chunks that failed and wait out a backoff.
    package var failedChunks = 0
    /// How many times the server left the chunk unanswered `BootstrapJob.slowServerLimit` times in a row
    /// (`SnapshotStanding.serverSlow`), each followed by a long pause and another round of tries.
    package var slowServerPauses = 0

    /// An empty report.
    package init() {}
}

/// A chunk with what its application compares against.
private struct PlannedChunk: Sendable {
    /// The rooms.
    let chunk: BootstrapChunk
    /// The commit at which the chunk is requested: stream keys written after it win.
    let issuedAt: CommitSeq
    /// The stream's continuity epoch.
    let epoch: ContinuityEpoch
    /// The `set_presence` of the chunk: the role's, from the user's choice in the same snapshot (DC 6.3 step 2).
    let presence: SyncSetPresence
}

/// What one snapshot read for the next chunk.
private struct ChunkRead: Sendable {
    /// The store's lifecycle: chunks run only once the skeleton committed.
    let lifecycle: StoreLifecycle
    /// The stream position.
    let position: StoredStreamPosition
    /// The pending rooms.
    let pending: [PlannedRoom]
    /// The presence the user chose.
    let presence: OwnPresence
}

/// How one chunk ended.
private enum ChunkResult {
    /// Applied, with the number of its rooms.
    case applied(Int)
    /// Re-run from pending (its bytes vanished).
    case restart
    /// Failed; retried after a backoff, unchanged unless the failure was charged to the chunk.
    case failed(JobFailure, ChunkFailure)
    /// A stop took effect.
    case stopped
    /// The job's task was cancelled: it ends as a killed process would, its chunk left to the next job.
    case cancelled
}

/// A fetched chunk: its body, or how the chunk ended without one.
private enum FetchedChunk {
    /// The body to apply.
    case body(JSONBody)
    /// The chunk ended before its body.
    case ended(ChunkResult)
}

/// What a failed chunk says about the next try.
private enum ChunkFailure {
    /// The server answered the chunk with a failure (`BootstrapAttemptCharge.spent`): its rooms spent an attempt, and
    /// the next chunk is read again from the pending rows.
    case charged
    /// No answer in time: the client's first-byte deadline passed, the connection was lost after the request left, or
    /// a gateway answered 504. The same chunk is asked again; these count toward `BootstrapJob.slowServerLimit`.
    case unanswered
    /// Another failure outside the chunk (the server's availability, the session, storage): the same chunk is asked
    /// again.
    case outside

    /// Whether `failure` is a chunk the server did not answer in time.
    static func unanswered(_ failure: NetworkFailure) -> Bool {
        switch failure {
        case .connectivity(.lostAfterSend): true
        case .serverUnavailable(let status): status == gatewayTimeout
        default: false
        }
    }

    /// HTTP 504 Gateway Timeout.
    private static let gatewayTimeout = 504
}
