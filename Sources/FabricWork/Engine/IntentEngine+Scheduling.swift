internal import FabricCore
internal import FabricStore
internal import os

/// Scheduling of `IntentEngine`: one snapshot per reconcile decides what starts (DC 5.2, 5.4).
extension IntentEngine {
    /// Reads a snapshot and starts every plan the lanes, dependencies, path and slots allow, in the snapshot's
    /// start order (creation order, with each ranking kind's intents in the kind's order); a snapshot that
    /// cannot be read is logged and read again after a backoff (`retryScheduling`), or at the next event if that
    /// comes first. A loop cancelled while the snapshot was read starts nothing: the owner is yielding and the next
    /// owner schedules from the store. The slots in use are counted once and kept current as plans start, so a
    /// reconcile costs one pass over the live rows however many of them are due (backbone 9.1: a yield must not
    /// wait for quadratic scheduling).
    func reconcile(mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) async {
        statistics.reconciled()
        let waited = Set(waiters.keys)
        let kinds = kinds
        let census = census
        let snapshot: EngineSnapshot
        do {
            snapshot = try await readers.read { snapshot throws(StoreFailure) in
                try EngineSnapshotReader.read(
                    LiveRowBuffer(reading: snapshot, census: census), waitingFor: waited, kinds: kinds, in: snapshot,
                    census: census)
            }.value
        } catch {
            Log.intents.error("intent engine could not read the store: \(cases: error)")
            retryScheduling(mailbox: mailbox, group: &group)
            return
        }
        schedulingRead()
        statistics.read(rows: snapshot.headers.count, steps: snapshot.statementSteps)
        guard !Task.isCancelled else {
            return
        }
        absorbSnapshot(snapshot)
        let touched = EngineSnapshotReader.touched(snapshot.watches, by: pendingChanges)
        pendingChanges = DirtySet()
        let schedule = LaneSchedule(snapshot)
        var slots = SlotUsage(tracking.values, counting: &statistics)
        for header in snapshot.headers {
            guard case .known(let registered, let placement) = kinds.compatibility(of: header) else {
                continue
            }
            let current = tracking[header.id] ?? IntentTracking()
            tracking[header.id] = current
            switch header.state {
            case .pending:
                guard schedule.mayRun(header), case .due(let action) = current.activity else {
                    continue
                }
                startDue(header, registered, placement, action: action, slots: &slots, mailbox: mailbox, group: &group)
            case .awaitingObservation:
                observe(
                    header, registered, placement, touched: touched, slots: &slots, mailbox: mailbox, group: &group)
            case .parked, .failed, .succeeded, .cancelled:
                continue
            }
        }
    }

    /// Records a snapshot's live set and resolves handles of intents that settled. It keeps the identifiers of the
    /// live rows, the headers of the waited-for ones only (`WaitedHeaders`, counted with the snapshot's rows), and
    /// forgets the tracking of rows no longer live in place: a dictionary of every live header and a rebuilt tracking
    /// table were blocks of hundreds of kilobytes on every reconcile of a large catch-up (backbone 9.1). Checks owed to
    /// rows no longer live are dropped here, however the row went, so the owed set never holds more than the live rows.
    func absorbSnapshot(_ snapshot: EngineSnapshot) {
        var live = Set<IntentID>(minimumCapacity: snapshot.headers.count)
        var waitedLive = WaitedHeaders(census: census)
        for header in snapshot.headers {
            live.insert(header.id)
            if waiters[header.id] != nil {
                waitedLive.keep(header)
            }
        }
        seen.formUnion(live)
        recheckOwed.formIntersection(live)
        statistics.visited(trackingEntries: tracking.count)
        let busy = checking.union(controlled).union(
            tracking.compactMap { id, entry in
                guard case .running = entry.activity else { return nil }
                return id
            })
        statistics.visited(trackingEntries: tracking.count)
        stopStepsWithoutRows(live: live)
        for id in tracking.keys.filter({ !live.contains($0) && !busy.contains($0) }) {
            dropCheckRetry(of: id)
            dropBound(of: id)
            tracking[id] = nil
        }
        for id in waiters.keys where !busy.contains(id) {
            if let header = waitedLive[id] {
                switch (header.state, header.parkReason, header.terminalReason) {
                case (.parked, .known(let reason), _): settle(id, .parked(reason))
                case (.failed, _, .known(let reason)): settle(id, .failed(reason))
                default: continue
                }
                continue
            }
            switch snapshot.settledWaits[id] {
            case .kept(.succeeded): settle(id, .succeeded)
            case .kept(.cancelled): settle(id, .cancelled)
            case .noRow(.tombstoned): settle(id, .removed)
            case .noRow(.none) where seen.contains(id): settle(id, .removed)
            default: continue
            }
        }
    }

    /// Stops every plan in flight whose intent's row the snapshot no longer holds live (`IntentTracking.stepStop`). The
    /// row went in a committed transaction: a user's cancel or delete, a withdrawal, a dismissal, or the step's own
    /// settling commit. Whatever the step would still do can no longer be recorded (its guarded write finds the row
    /// gone), so a request it has on the wire is closed instead of run to its answer: a cancelled upload sends no more
    /// bytes. A step whose own commit removed the row has nothing left to stop; its completion stands
    /// (`StepRunner.perform(_:unless:in:)`).
    func stopStepsWithoutRows(live: Set<IntentID>) {
        for (id, entry) in tracking where !live.contains(id) {
            guard case .running = entry.activity, let stop = entry.stepStop else {
                continue
            }
            tracking[id]?.stepStop = nil
            stop.notify()
        }
    }

    /// Starts the due action of a pending lane head, claiming a remote slot in `slots` when it starts a remote
    /// plan.
    func startDue(
        _ header: IntentHeader, _ registered: RegisteredKind, _ placement: StepPlacement, action: RetryAction,
        slots: inout SlotUsage, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        let planned: PlannedAction =
            switch (placement, action) {
            case (.local(.ordinary), _): .local
            case (.local(.freezesRequest), _): .freezeThenRemote
            case (.remote, .verifyStep): .verify
            case (.remote, .runStep), (.remote, .readBackObservation):
                .remote(tracking[header.id]?.origin ?? .possiblyAttempted)
            }
        if case .local = planned {
            start(header, registered, .local, slot: .local, mailbox: mailbox, group: &group)
            return
        }
        let bound = registered.behaviour.connectivityBound(of: header.lane)
        guard case .satisfied = path else {
            tracking[header.id]?.activity = .waitingForPath(then: action)
            boundWaitsForPath(header.id, bound: bound, mailbox: mailbox, group: &group)
            return
        }
        if let bound, !boundAdmits(header.id, bound: bound, mailbox: mailbox, group: &group) {
            return
        }
        let pool = pool(of: header, registered)
        guard limits.admits(pool, inUse: slots) else {
            return
        }
        slots.claim(pool)
        start(header, registered, planned, slot: .remote(pool), mailbox: mailbox, group: &group)
    }

    /// Starts watching an awaiting intent, checks it after matching changes (`touched`: the intents whose
    /// watches the latest commits can satisfy), once more after a check that was in flight when such a change came
    /// and after the local backoff of a check that hit storage trouble (`recheckOwed`), and reads back at its
    /// deadline, claiming a remote slot in `slots` for the read-back.
    func observe(
        _ header: IntentHeader, _ registered: RegisteredKind, _ placement: StepPlacement, touched: Set<IntentID>,
        slots: inout SlotUsage, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        switch tracking[header.id]?.activity {
        case .due(.readBackObservation):
            guard case .satisfied = path else {
                tracking[header.id]?.activity = .waitingForPath(then: .readBackObservation)
                return
            }
            let pool = pool(of: header, registered)
            guard limits.admits(pool, inUse: slots) else {
                return
            }
            slots.claim(pool)
            start(header, registered, .observationDeadline, slot: .remote(pool), mailbox: mailbox, group: &group)
        case .due:
            lastToken += 1
            let token = lastToken
            tracking[header.id]?.activity = .observing(token: token)
            if case .remote(_, .observation(let deadline)) = placement {
                let clock = clock
                let id = header.id
                group.addTask("work.intent.observationDeadline") {
                    do {
                        try await clock.sleep(for: deadline)
                    } catch {
                        return
                    }
                    mailbox.post(.timerFired(id, token: token))
                }
            }
            check(header, registered, mailbox: mailbox, group: &group)
        case .observing where touched.contains(header.id) || recheckOwed.contains(header.id):
            check(header, registered, mailbox: mailbox, group: &group)
        default:
            return
        }
    }

    /// Spawns one observation check unless one is in flight. A check asked for while one is in flight is owed
    /// instead: the snapshot of the one in flight may predate the commit that asked, and nothing else would check
    /// again, so an effect committed during a check would wait for the deadline's read-back, or forever on a clock
    /// that never reaches it. A check that starts replaces the intent's pending check retry, whose timer it cancels.
    func check(
        _ header: IntentHeader, _ registered: RegisteredKind, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        guard checking.insert(header.id).inserted else {
            if recheckOwed.insert(header.id).inserted {
                statistics.owedCheck()
            }
            return
        }
        recheckOwed.remove(header.id)
        dropCheckRetry(of: header.id)
        let plan = StepPlan(
            header: header, kind: registered, action: .checkObservation,
            localAttempt: tracking[header.id]?.localAttempt ?? .first)
        let runner = runner
        group.addTask("work.intent.check") {
            mailbox.post(.observationChecked(plan.header.id, await runner.perform(plan)))
        }
    }

    /// Owes an observing intent a check once the local backoff of a check that hit storage trouble ends (backbone 5.2,
    /// DC 5.4), one local attempt further on: dropping the failed check would leave the intent unchecked until its
    /// deadline's read-back, or for good on a clock that never reaches it. The deadline keeps running from when the
    /// engine started watching, and a check a matching commit starts in the meantime replaces this one (`check`).
    /// An intent has at most one such timer: the one this replaces is cancelled.
    func retryCheck(
        _ id: IntentID, after delay: Duration, mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        guard case .observing = tracking[id]?.activity else {
            return
        }
        let next = (tracking[id]?.localAttempt ?? .first).next
        tracking[id]?.localAttempt = next
        dropCheckRetry(of: id)
        lastToken += 1
        let timer = EngineTimer(token: lastToken, cancellation: WakeSignal())
        tracking[id]?.checkRetry = timer
        startCancellableTimer(
            "work.intent.checkRetryTimer", after: delay, timer, posting: .timerFired(id, token: timer.token),
            mailbox: mailbox, group: &group)
    }

    /// Cancels the check retry timer of `id`, if one runs, and forgets it: a check replaced it, or the intent's
    /// observation ended (its deadline, a settle, the row gone), so the timer returns at once instead of sleeping out
    /// its backoff for nothing.
    func dropCheckRetry(of id: IntentID) {
        tracking[id]?.checkRetry?.cancel()
        tracking[id]?.checkRetry = nil
    }

    /// Reads the store again after the local backoff of a scheduling snapshot that could not be read (backbone 5.2:
    /// `busy` and `io` are transient): without it, an intent due now, a check owed or the read-back of a passed
    /// deadline waits for the next unrelated event, or for good on a clock nobody moves. The backoff is the
    /// `mustSucceed` one (2 s, 4 s, ... up to 300 s, never giving up) of the reads failed in a row, since scheduling
    /// is the engine's own work; at most one timer runs, and a read that works cancels it (`schedulingRead`).
    func retryScheduling(mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup) {
        let attempt = schedulingRetry.attempt
        schedulingRetry.attempt = attempt.next
        guard schedulingRetry.timer == nil else {
            return
        }
        lastToken += 1
        let timer = EngineTimer(token: lastToken, cancellation: WakeSignal())
        schedulingRetry.timer = timer
        let delay = RetryPolicy.backoff(profile: .mustSucceed, attempt: attempt, jitter: jitter.next())
        startCancellableTimer(
            "work.engine.schedulingRetry", after: delay, timer, posting: .schedulingRetryDue(token: timer.token),
            mailbox: mailbox, group: &group)
    }

    /// A scheduling snapshot was read: the next failed read starts the backoff from the first attempt, and a retry
    /// timer still running is not needed.
    func schedulingRead() {
        schedulingRetry.attempt = .first
        schedulingRetry.timer?.cancel()
        schedulingRetry.timer = nil
    }

    /// Waits `delay` in a child labelled `label`, then posts `event`, unless `timer` is cancelled first, which ends the
    /// wait at once without posting.
    func startCancellableTimer(
        _ label: String, after delay: Duration, _ timer: EngineTimer, posting event: EngineEvent,
        mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        let clock = clock
        let deadline = clock.now.advanced(by: delay)
        let cancellation = timer.cancellation
        let generation = cancellation.generation
        group.addTask(label) {
            guard case .deadline = await clock.wait(until: deadline, or: cancellation, since: generation) else {
                return
            }
            mailbox.post(event)
        }
    }

    /// Spawns a plan in a child task; none once the owner's gate of requests closed for a retirement's teardown, which
    /// lets only the steps already on the wire end (EI 1.34).
    func start(
        _ header: IntentHeader, _ registered: RegisteredKind, _ action: PlannedAction, slot: SlotClaim,
        mailbox: EngineMailbox, group: inout TrackedDiscardingTaskGroup
    ) {
        guard !wire.isClosed else {
            return
        }
        let stop = WakeSignal()
        tracking[header.id]?.activity = .running(slot)
        tracking[header.id]?.stepStop = stop
        statistics.started()
        let plan = StepPlan(
            header: header, kind: registered, action: action, localAttempt: tracking[header.id]?.localAttempt ?? .first)
        let runner = runner
        let activity = time.activity
        group.addTask("work.intent.step") {
            mailbox.post(.stepFinished(plan.header.id, await runner.perform(plan, unless: stop, in: activity)))
        }
    }

    /// Waits `delay`, then makes the intent due for `action` (unless its token was replaced meanwhile).
    func startTimer(
        _ id: IntentID, after delay: Duration, then action: RetryAction, mailbox: EngineMailbox,
        group: inout TrackedDiscardingTaskGroup
    ) {
        lastToken += 1
        let token = lastToken
        tracking[id]?.activity = .retrying(token: token, then: action)
        let clock = clock
        group.addTask("work.intent.retryTimer") {
            do {
                try await clock.sleep(for: delay)
            } catch {
                return
            }
            mailbox.post(.timerFired(id, token: token))
        }
    }

    /// The remote pool of an intent (DC 5.2).
    func pool(of header: IntentHeader, _ registered: RegisteredKind) -> RemotePool {
        if case .maintenance = registered.behaviour.profile {
            return .maintenance
        }
        switch header.lane {
        case .independent:
            return .independent
        case .serial(let text, _):
            switch LaneKind(storedText: text) {
            case .room, .call, .verification: return .roomLanes
            case .independent, .sharedDocument, .accountSecurity, .profile, .deviceRenames, .administration, .identityGate, .signatureUploads, .none:
                return .otherSerialLanes
            }
        }
    }
}
