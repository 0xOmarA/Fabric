package import FabricCore
internal import FabricAPI
internal import FabricWork
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
internal import os

/// The bootstrap of a new stream (DC 6.5): after the skeleton, the app fetches each joined room's complete state, its
/// latest events and its receipts in chunks of room-filtered requests without `since`, applying each chunk with the
/// stream's applier in bounded units.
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
    /// The injected continuous clock.
    private let clock: SyncClock
    /// Whether this instance returned rows left in flight by an earlier process to pending.
    private var resetDone = false
    /// Consecutive first-byte timeouts of chunk requests.
    private var attempt = 0
    /// Consecutive failed chunks, for the maintenance backoff.
    private var failures = 0

    /// A job over `parts`, stopped through `stop`.
    package init(parts: SyncEngineParts, stop: SyncStopSwitch) {
        self.parts = parts
        self.stop = stop
        applier = BatchApplier(
            account: parts.user, crypto: parts.crypto, verification: parts.verification, kinds: parts.kinds, acceptance: parts.directAcceptance)
        clock = SyncClock(parts.time.continuous)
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
                failures = 0
                attempt = 0
                report.chunks += 1
                report.rooms += rooms
            case .restart:
                report.restarts += 1
            case .failed(let failure):
                failures += 1
                report.failedChunks += 1
                try await backoff(after: failure)
            case .stopped:
                return report
            case .cancelled:
                throw .cancelled
            }
        }
    }

    /// The next chunk, or `nil` when no room is pending or the store has no stream yet.
    private func nextChunk() async throws(SyncEngineFailure) -> PlannedChunk? {
        do {
            let read = try await parts.readers.read { snapshot throws(StoreFailure) -> ChunkRead in
                ChunkRead(
                    lifecycle: try snapshot.storeMeta().lifecycle, position: try snapshot.streamPosition(),
                    pending: try BootstrapPlanStore.pending(limit: BootstrapChunk.roomLimit, in: snapshot),
                    presence: try PresenceOutbox.chosen(in: snapshot))
            }
            guard read.value.lifecycle == .initialized else {
                return nil
            }
            let chunk = BootstrapChunk(choosingFrom: read.value.pending)
            guard !chunk.rooms.isEmpty else {
                return nil
            }
            return PlannedChunk(
                chunk: chunk, issuedAt: read.version.commitSeq, epoch: read.value.position.planned.epoch,
                presence: RequestTiming.setPresence(role: parts.role, chosen: read.value.presence))
        } catch {
            throw Self.exit(for: error) ?? .storageUnavailable(error)
        }
    }

    /// Fetches and applies one chunk.
    private func run(_ planned: PlannedChunk) async -> ChunkResult {
        let trace = TraceID.random()
        let spill = BootstrapSpill(paths: parts.store.paths)
        defer { spill.delete() }
        do {
            try await write(JobName("bootstrap"), trace) { txn throws(StoreFailure) in try BootstrapPlanStore.markInFlight(planned.chunk.rooms, in: &txn) }
        } catch {
            return .failed(.classified(.storageTransient))
        }
        let received: Received<RawResponseBody>
        do {
            received = try await parts.sender.send(
                BootstrapSyncRequest(rooms: planned.chunk.rooms, presence: planned.presence, attempt: attempt), scope: .account(parts.store.account),
                options: SendOptions(priority: .maintenance, trace: trace))
        } catch {
            if case .cancelled = error, case .stopping = stop.current {
                await returnToPending(planned)
                return .stopped
            }
            switch BootstrapAttemptCharge(error) {
            case .spent: await returnFailed(planned)
            case .spared: await returnToPending(planned)
            }
            if case .connectivity(.lostAfterSend) = error {
                attempt = min(attempt + 1, 16)
            }
            return .failed(.classified(error.failureClass ?? .outcomeUnknown))
        }
        return await apply(received, planned: planned, spill: spill, trace: trace)
    }

    /// Applies a chunk's response unit by unit. A stop that does not finish a flowing response, or the task's
    /// cancellation, ends it before the next unit, as a kill between units would: the units already committed stay
    /// (their rooms are done), and the rest of the chunk returns to pending.
    private func apply(_ received: Received<RawResponseBody>, planned: PlannedChunk, spill: BootstrapSpill, trace: TraceID) async -> ChunkResult {
        let body: JSONBody
        do {
            body = try spill.body(for: received.value.body)
        } catch {
            await returnToPending(planned)
            return .failed(.classified(.protocolViolation))
        }
        var cursor: SegmentCursor
        do {
            let reader = try JSONStreamReader(body: body, layout: SegmentBudget.standard.streamLayout)
            let frame = ResponseFrame(
                continuity: .initial(previous: nil), scope: .complete(SyncFilter.snapshot(planned.chunk.rooms).completeSelection),
                timelineLimit: try SyncFilter.snapshot(planned.chunk.rooms).timelineLimit(), account: parts.user, ordering: .received,
                budget: .standard)
            cursor = try SegmentCursor(reader: reader, frame: frame, head: .discard)
        } catch {
            await returnFailed(planned)
            return .failed(.classified(.protocolViolation))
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
            let began = ContinuousClock.now
            do {
                let outcome = try await write(JobName("bootstrap"), trace) { txn throws(StoreFailure) in
                    try applier.apply(unit, delivery: delivery, ledger: current, prepared: .none, in: &txn)
                }
                ledger = outcome.ledger
                outcome.malformedTimeline.log(trace: trace)
            } catch {
                await returnToPending(planned)
                return .failed(Self.jobFailure(error))
            }
            parts.observer.progressed(.segmentCommitted(index: unit.index, transaction: began.duration(to: ContinuousClock.now)))
        }
        let unmentioned = planned.chunk.rooms.filter { !ledger.finishedRooms.contains($0) }
        do {
            try await write(JobName("bootstrap"), trace) { txn throws(StoreFailure) in
                for room in unmentioned {
                    try BootstrapPlanStore.markDone(room, in: &txn)
                }
            }
        } catch {
            return .failed(Self.jobFailure(error))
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

    /// Waits out the maintenance backoff after a failed chunk, or until a stop.
    private func backoff(after failure: JobFailure) async throws(SyncEngineFailure) {
        guard case .classified(let failureClass) = failure else {
            return
        }
        if let exit = Self.exit(for: failureClass) {
            throw exit
        }
        let attempt = (try? RetryAttempt(max(failures, 1))) ?? .first
        let delay = RetryPolicy.backoff(profile: .maintenance, attempt: attempt, jitter: parts.jitter.next())
        let sleep = clock.sleep
        let stop = self.stop
        await withTaskGroup(of: Void.self) { group in
            group.addTask { try? await sleep(delay) }
            group.addTask { await stop.waitForStop() }
            await group.next()
            group.cancelAll()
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
    /// Failed; retried after a backoff.
    case failed(JobFailure)
    /// A stop took effect.
    case stopped
    /// The job's task was cancelled: it ends as a killed process would, its chunk left to the next job.
    case cancelled
}
