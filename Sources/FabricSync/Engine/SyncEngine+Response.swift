internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import Foundation
internal import Synchronization
internal import os

/// Issuing a request and applying its response (DC 6.3 steps 3 to 7).
extension SyncEngine {
    /// Issues `plan` on the sync lane, forwarding received bytes as liveness, and honours a stop meanwhile: a yield
    /// cancels the request only while it has received no byte; every other stop cancels it at once. Whether a byte
    /// arrived is asked of the byte source when the yield arrives (the head counts, as for the coordinator's own
    /// cancellation of byte-less requests), since the published totals count body bytes only and reach the watch
    /// through a task of their own, which a yield can outrun.
    func issue(_ plan: RequestPlan) async -> IssueOutcome {
        let interval = Signposts.begin(.syncRequest)
        defer { interval.end() }
        let trace = TraceID.random()
        let started = clock.elapsed()
        let watch = ByteWatch()
        let sender = parts.sender
        let scope = RequestScope.account(parts.store.account)
        let bytes = parts.bytes
        let observer = parts.observer
        let stop = self.stop
        let endpoint = plan.endpoint
        let result = await withTrackedTaskGroup(in: parts.time.activity, of: IssueEvent.self) { group -> IssueResult in
            group.addTask("sync.request") {
                do throws(NetworkFailure) {
                    return .answered(try await sender.send(endpoint, scope: scope, options: SendOptions(priority: .userInitiated, trace: trace)))
                } catch {
                    return .failed(error)
                }
            }
            group.addTask("sync.request.bytes") {
                await bytes.forwardReceivedBytes(of: trace) { total in
                    watch.record(total)
                    observer.progressed(.responseBytes(total))
                }
                return .bytesEnded
            }
            group.addTask("sync.request.stop") {
                await stop.waitForStop()
                return .stopRequested
            }
            while let event = await group.next() {
                switch event {
                case .answered(let received):
                    group.cancelAll()
                    return .received(received)
                case .failed(let failure):
                    group.cancelAll()
                    return .failed(failure)
                case .bytesEnded:
                    continue
                case .stopRequested:
                    guard case .stopping(let reason) = stop.current else {
                        continue
                    }
                    guard reason.finishesFlowingResponse else {
                        group.cancelAll()
                        continue
                    }
                    if !watch.hasBytes, !(await bytes.hasResponseBytes(of: trace)) {
                        group.cancelAll()
                    }
                }
            }
            return .failed(.cancelled)
        }
        let elapsed = clock.elapsed() - started
        switch result {
        case .received(let received):
            return .received(received, elapsed: elapsed)
        case .failed(let failure):
            if case .cancelled = failure, case .stopping(let reason) = stop.current {
                return .stopped(reason)
            }
            return .failed(failure, elapsed: elapsed, receivedBytes: watch.hasBytes)
        }
    }

    /// Applies one response unit by unit (DC 6.4), the position only in the final unit; returns how it ended.
    func apply(
        _ received: Received<RawResponseBody>, plan: RequestPlan, elapsed: Duration, commitAtIssue: CommitSeq, stored: ReceiptStamp
    ) async -> ApplyResult {
        parts.observer.activity(.applying)
        let jitter = parts.jitter.next()
        let reader: JSONStreamReader
        let parse = Signposts.begin(.syncParse)
        do {
            reader = try await Self.indexBody(received.value.body, layout: parts.budget.streamLayout)
        } catch {
            parse.end()
            return .failed(failures.unreadableResponse(jitter: jitter))
        }
        parse.end()
        if case .fail = SyncCrashPoints.afterParse.reach() {
            return .failed(failures.storage(SyncCrashPoints.injected(SyncCrashPoints.afterParse), jitter: jitter))
        }
        let receipt = parts.machine.stamp(received.receivedAt)
        let window = observationWindow(for: plan, receivedAt: received.receivedAt, receipt: receipt, stored: stored)
        let kind = plan.batchKind(window: window)
        var cursor: SegmentCursor
        let digest: SyncPositionDigest
        do {
            cursor = try SegmentCursor(
                reader: reader, frame: try frame(for: plan, serverDate: received.serverDate), head: .apply(received.value.body),
                census: parts.census)
            digest = try plan.planned.digest()
        } catch let failure as NormalizeError {
            return .failed(decision(for: failure, jitter: jitter))
        } catch {
            return .failed(failures.storage(.constraint(ConstraintName(kind: .storeInvariant, detail: "sync request plan")), jitter: jitter))
        }
        answerRead()
        let response = StreamResponse(
            kind: kind, planned: plan.planned, nextBatch: cursor.head.nextBatch, filterDigest: liveDigest, issuedAtCommit: plan.issuedAt,
            serverTime: received.serverDate, trace: received.trace.id, receipt: receipt)
        if isCatchUp(window) {
            report(freshness: .catchingUp(since: commitAtIssue))
        }
        let outcome = await applyUnits(&cursor, response: response, digest: digest, receivedAt: received.receivedAt, jitter: jitter)
        guard case .applied = outcome else {
            return outcome
        }
        if case .fail = SyncCrashPoints.afterCommitBeforePublish.reach() {
            return .failed(failures.storage(SyncCrashPoints.injected(SyncCrashPoints.afterCommitBeforePublish), jitter: jitter))
        }
        finishResponse(cursor: cursor, plan: plan, receivedAt: received.receivedAt, elapsed: elapsed)
        if case .skeleton(.afterContinuityLoss) = plan.kind {
            await JoinedRoomsReconciliation(parts: parts).reconcile(present: cursor.presentRooms)
        }
        return .applied
    }

    /// The server answered and its document was indexed, its head read, before any unit commits: the engine is
    /// `healthy` from here (`report(health:)` says so once per run), and the server's streaks end
    /// (`FailurePolicy.answerIndexed`). A long catch-up after server trouble shows as catching up while it is applied,
    /// a run stopped before its response is applied in full still clears what an earlier run reported (CR-W13-164), and
    /// a storage fault while the units commit is the store's problem, never the server's: before CR-W13-169 the engine
    /// said `healthy` only at the first committed unit, so a full disk at that unit kept the server's earlier trouble.
    private func answerRead() {
        failures.answerIndexed()
        report(health: .healthy)
    }

    /// Commits the units of `cursor` in order, checking the stop between them.
    private func applyUnits(
        _ cursor: inout SegmentCursor, response: StreamResponse, digest: SyncPositionDigest, receivedAt: ContinuousClock.Instant, jitter: Jitter
    ) async -> ApplyResult {
        var ledger = ResponseLedger()
        let applier = self.applier
        while true {
            let next: SyncUnit?
            do {
                let normalize = Signposts.begin(.syncNormalize)
                defer { normalize.end() }
                next = try cursor.next()
            } catch {
                return .failed(decision(for: error, jitter: jitter))
            }
            guard let unit = next else {
                return .applied
            }
            if case .stopping(let reason) = stop.current, !reason.finishesFlowingResponse {
                return .stopped(reason)
            }
            let segment = Signposts.begin(.syncSegment)
            defer { segment.end() }
            let current = ledger
            let delivery = ApplyDelivery.stream(response)
            let prepare = Signposts.begin(.syncPrepare)
            let prepared = await readBackMemberships(of: unit, trace: response.trace)
            prepare.end()
            let watch = Stopwatch.start()
            do {
                let commit = Signposts.begin(.syncCommit)
                defer { commit.end() }
                // The live stream goes before queued history pages (`WriteUrgency`).
                let urgent = parts.writer.urgency.begin()
                defer { urgent.end() }
                let committed = try await parts.writer.write(
                    .syncBatch(response.trace, response.kind, unit.batchSegment, position: digest), context: parts.context(receivedAt: receivedAt)
                ) { txn throws(StoreFailure) in
                    try applier.apply(unit, delivery: delivery, ledger: current, prepared: prepared, in: &txn)
                }
                ledger = committed.value.ledger
                committed.value.malformedTimeline.report(trace: response.trace, to: parts.observer, log: parts.log)
            } catch {
                return .failed(failures.storage(error, jitter: jitter))
            }
            parts.observer.progressed(.segmentCommitted(index: unit.index, transaction: watch.elapsed().reported))
            let point: CrashPoint =
                switch unit.content {
                case .statePart: SyncCrashPoints.afterStatePart(unit.index)
                case .head, .rooms: SyncCrashPoints.afterSegment(unit.index)
                }
            if case .fail = point.reach() {
                return .failed(failures.storage(SyncCrashPoints.injected(point), jitter: jitter))
            }
        }
    }

    /// The own memberships of `unit`'s rooms whose section contradicts the stored own membership without an own member
    /// event, read back from the server before the unit's transaction (DC 9.1 "before changing anything", BB CR-W13-4):
    /// the transition then commits with the room's timeline, so its notification horizon sits below the room's new
    /// events and their gap (PN 1.7.3). A room whose read fails or decides nothing is left to the transaction's
    /// mismatch, which changes nothing and queues `sync.verifyOwnMembership`. Rooms are read one after another; a
    /// mismatch is rare (a lazy server's join, a lost leave), and nothing is read for a unit without one.
    private func readBackMemberships(of unit: SyncUnit, trace: TraceID) async -> PreparedRooms {
        guard case .rooms(_, let rooms) = unit.content else {
            return .none
        }
        let deltas = rooms.compactMap { room -> RoomDelta? in
            guard case .delta(let roomUnit) = room else {
                return nil
            }
            return roomUnit.delta
        }
        guard !deltas.isEmpty else {
            return .none
        }
        let ingest = RoomStateIngest(account: parts.user)
        let mismatched: [RoomId]
        do {
            mismatched = try await parts.readers.read { snapshot throws(StoreFailure) in
                var found: [RoomId] = []
                for delta in deltas where try ingest.needsOwnMembershipRead(delta, in: snapshot) {
                    found.append(delta.room)
                }
                return found
            }.value
        } catch {
            return .none
        }
        var readBacks: [RoomId: OwnMembership] = [:]
        for room in mismatched {
            do {
                let reading = try await VerifyOwnMembershipKind.read(
                    room, user: parts.user, sender: parts.sender, scope: .account(parts.store.account), priority: .userInitiated, trace: trace)
                readBacks[room] = reading.decided
            } catch {
                Log.sync.info("own membership read before applying a room failed; the room's mismatch queues the verification")
            }
        }
        return readBacks.isEmpty ? .none : PreparedRooms(rooms: [:], readBacks: readBacks)
    }

    /// The bookkeeping after a response's final unit committed: the spill file goes, typing and presence are
    /// published, the receipt is remembered for the next observation window, the guard counts, and the stream is
    /// `live`: whatever the request (the skeleton, the immediate request after an acquisition, a wake or a reconnect, a
    /// long poll), its whole answer is applied, so the stored position is the server's latest answer (DC 6.3; reported
    /// only after long polls before CR-W13-164, which left a caught-up account `catchingUp` until its first long poll
    /// returned, up to 30 s on a quiet account).
    private func finishResponse(cursor: SegmentCursor, plan: RequestPlan, receivedAt: ContinuousClock.Instant, elapsed: Duration) {
        Self.deleteSpill(parts.store.paths)
        parts.ephemeral.record(typing: cursor.typing, presence: cursor.head.presence, receivedAt: receivedAt)
        lastReceipt = ObservedReceipt(token: cursor.head.nextBatch, at: receivedAt)
        let idle = plan.planned.since == cursor.head.nextBatch && cursor.isEmptyResponse && plan.isLongPoll && elapsed < .seconds(1)
        nonAdvancing = idle ? nonAdvancing + 1 : 0
        report(freshness: .live)
    }

    /// The observation window of a response to `plan` received at `receivedAt` (backbone 2.3, BB CR-W13-4): continuous
    /// when its `since` came from a response this engine instance received; otherwise from the machine receipt stored
    /// with `since` to this response's own (`receipt`), when both were stamped in this boot session, whichever process
    /// received the earlier one; `unobserved` for a skeleton and when neither holds.
    private func observationWindow(
        for plan: RequestPlan, receivedAt: ContinuousClock.Instant, receipt: ReceiptStamp, stored: ReceiptStamp
    ) -> ObservationWindow {
        guard let since = plan.planned.since else {
            return .unobserved
        }
        if let last = lastReceipt, since == last.token {
            return .continuous(span: max(.zero, last.at.duration(to: receivedAt)))
        }
        guard case .machine(let earlier) = stored, case .machine(let now) = receipt else {
            return .unobserved
        }
        return earlier.window(to: now)
    }

    /// The normaliser's frame of a response to `plan`.
    private func frame(for plan: RequestPlan, serverDate: Knowledge<ServerInstant>) throws(TimelineLimitError) -> ResponseFrame {
        switch plan.planned {
        case .skeleton:
            ResponseFrame(
                continuity: .initial(previous: nil), scope: .complete(plan.filter.completeSelection), timelineLimit: try plan.filter.timelineLimit(),
                account: parts.user, ordering: .activityRank(receivedAt: serverDate), budget: parts.budget)
        case .incremental(let since, _):
            ResponseFrame(
                continuity: .incremental(since: since), scope: .delta, timelineLimit: try plan.filter.timelineLimit(), account: parts.user,
                ordering: .received, budget: parts.budget)
        }
    }

    /// What follows a normalisation failure: a body without `next_batch` is unreadable; a body whose bytes vanished
    /// (the spill file was removed) is simply requested again.
    private func decision(for failure: NormalizeError, jitter: Jitter) -> FailureDecision {
        switch failure {
        case .head(.missingNextBatch): failures.unreadableResponse(jitter: jitter)
        case .head(.unreadable), .unreadable: .reread
        }
    }

    /// Whether a response's window shows a catch-up rather than a live response: longer than two long polls and
    /// 15 s.
    private func isCatchUp(_ window: ObservationWindow) -> Bool {
        switch window {
        case .continuous(let span): span > timing.pollTimeout * 2 + .seconds(15)
        case .unobserved: true
        }
    }

    /// Pass 1 of a response body, off the engine's executor (backbone 6.1).
    @concurrent private static func indexBody(_ body: JSONBody, layout: JSONStreamLayout) async throws(JSONStreamError) -> JSONStreamReader {
        try JSONStreamReader(body: body, layout: layout)
    }

    /// Deletes the stream's spill file after the final unit committed (backbone 2.1); a failure leaves scratch that
    /// the next acquisition deletes, and a retry overwrites the same name.
    private static func deleteSpill(_ paths: AccountPaths) {
        try? FileManager.default.removeItem(at: paths.spillFile(.sync))
    }
}

/// How a request ended.
enum IssueOutcome: Sendable {
    /// Answered.
    case received(Received<RawResponseBody>, elapsed: Duration)
    /// Failed with a classified failure.
    case failed(NetworkFailure, elapsed: Duration, receivedBytes: Bool)
    /// A stop cancelled it.
    case stopped(SyncStopReason)
}

/// How applying a response ended.
enum ApplyResult: Sendable {
    /// Every unit committed.
    case applied
    /// A stop took effect between units.
    case stopped(SyncStopReason)
    /// It failed; the decision says what follows.
    case failed(FailureDecision)
}

/// One event of the request's task group.
private enum IssueEvent: Sendable {
    /// The response arrived.
    case answered(Received<RawResponseBody>)
    /// The request failed.
    case failed(NetworkFailure)
    /// The byte stream ended.
    case bytesEnded
    /// A stop was requested.
    case stopRequested
}

/// The request's result inside the group.
private enum IssueResult: Sendable {
    /// Answered.
    case received(Received<RawResponseBody>)
    /// Failed.
    case failed(NetworkFailure)
}

/// Whether the running request has received response bytes (a reference shared with the byte watcher).
final class ByteWatch: Sendable {
    /// The latest total.
    private let total = Mutex(0)

    /// A watch with no bytes.
    init() {}

    /// Records a total.
    func record(_ count: Int) {
        total.withLock { $0 = max($0, count) }
    }

    /// Whether any byte arrived.
    var hasBytes: Bool {
        total.withLock { $0 > 0 }
    }
}
