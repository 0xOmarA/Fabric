internal import FabricCore
internal import FabricStore
internal import os

/// Scheduling of `IntentEngine`: one snapshot per reconcile decides what starts (DC 5.2, 5.4).
extension IntentEngine {
    /// Reads a snapshot and starts every plan the lanes, dependencies, path and slots allow; a snapshot that
    /// cannot be read is logged and the next event tries again.
    func reconcile(sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup) async {
        let waited = Set(waiters.keys)
        let snapshot: EngineSnapshot
        do {
            snapshot = try await readers.read { snapshot throws(StoreFailure) in
                try EngineSnapshotReader.read(waitingFor: waited, in: snapshot)
            }.value
        } catch {
            Log.intents.error("intent engine could not read the store: \(String(describing: error), privacy: .public)")
            return
        }
        absorbSnapshot(snapshot)
        let touched = EngineSnapshotReader.touched(snapshot.watches, by: pendingChanges)
        pendingChanges = DirtySet()
        let schedule = LaneSchedule(snapshot)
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
                startDue(header, registered, placement, action: action, sink: sink, group: &group)
            case .awaitingObservation:
                observe(header, registered, placement, touched: touched, sink: sink, group: &group)
            case .parked, .failed, .succeeded, .cancelled:
                continue
            }
        }
    }

    /// Records a snapshot's live set and resolves handles of intents that settled.
    func absorbSnapshot(_ snapshot: EngineSnapshot) {
        lastLive = snapshot.headers
        let live = Dictionary(snapshot.headers.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        seen.formUnion(live.keys)
        let busy = checking.union(controlled).union(
            tracking.compactMap { id, entry in
                guard case .running = entry.activity else { return nil }
                return id
            })
        tracking = tracking.filter { live[$0.key] != nil || busy.contains($0.key) }
        for id in waiters.keys where !busy.contains(id) {
            if let header = live[id] {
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

    /// Starts the due action of a pending lane head.
    func startDue(
        _ header: IntentHeader, _ registered: RegisteredKind, _ placement: StepPlacement, action: RetryAction,
        sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup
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
            start(header, registered, .local, slot: .local, sink: sink, group: &group)
            return
        }
        guard case .satisfied = path else {
            tracking[header.id]?.activity = .waitingForPath(then: action)
            return
        }
        let pool = pool(of: header, registered)
        guard limits.admits(pool, inUse: remoteSlotsInUse()) else {
            return
        }
        start(header, registered, planned, slot: .remote(pool), sink: sink, group: &group)
    }

    /// Starts watching an awaiting intent, checks it after matching changes (`touched`: the intents whose
    /// watches the latest commits can satisfy), and reads back at its deadline.
    func observe(
        _ header: IntentHeader, _ registered: RegisteredKind, _ placement: StepPlacement, touched: Set<IntentID>,
        sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup
    ) {
        switch tracking[header.id]?.activity {
        case .due(.readBackObservation):
            guard case .satisfied = path else {
                tracking[header.id]?.activity = .waitingForPath(then: .readBackObservation)
                return
            }
            let pool = pool(of: header, registered)
            guard limits.admits(pool, inUse: remoteSlotsInUse()) else {
                return
            }
            start(header, registered, .observationDeadline, slot: .remote(pool), sink: sink, group: &group)
        case .due:
            lastToken += 1
            let token = lastToken
            tracking[header.id]?.activity = .observing(token: token)
            if case .remote(_, .observation(let deadline)) = placement {
                let clock = clock
                let id = header.id
                group.addTask {
                    do {
                        try await clock.sleep(deadline)
                    } catch {
                        return
                    }
                    sink.yield(.timerFired(id, token: token))
                }
            }
            check(header, registered, sink: sink, group: &group)
        case .observing where touched.contains(header.id):
            check(header, registered, sink: sink, group: &group)
        default:
            return
        }
    }

    /// Spawns one observation check unless one is in flight.
    func check(
        _ header: IntentHeader, _ registered: RegisteredKind, sink: AsyncStream<EngineEvent>.Continuation,
        group: inout DiscardingTaskGroup
    ) {
        guard checking.insert(header.id).inserted else {
            return
        }
        let plan = StepPlan(header: header, kind: registered, action: .checkObservation, localAttempt: .first)
        let runner = runner
        group.addTask {
            sink.yield(.observationChecked(plan.header.id, await runner.perform(plan)))
        }
    }

    /// Spawns a plan in a child task.
    func start(
        _ header: IntentHeader, _ registered: RegisteredKind, _ action: PlannedAction, slot: SlotClaim,
        sink: AsyncStream<EngineEvent>.Continuation, group: inout DiscardingTaskGroup
    ) {
        tracking[header.id]?.activity = .running(slot)
        let plan = StepPlan(
            header: header, kind: registered, action: action, localAttempt: tracking[header.id]?.localAttempt ?? .first)
        let runner = runner
        group.addTask {
            sink.yield(.stepFinished(plan.header.id, await runner.perform(plan)))
        }
    }

    /// Waits `delay`, then makes the intent due for `action` (unless its token was replaced meanwhile).
    func startTimer(
        _ id: IntentID, after delay: Duration, then action: RetryAction, sink: AsyncStream<EngineEvent>.Continuation,
        group: inout DiscardingTaskGroup
    ) {
        lastToken += 1
        let token = lastToken
        tracking[id]?.activity = .retrying(token: token, then: action)
        let clock = clock
        group.addTask {
            do {
                try await clock.sleep(delay)
            } catch {
                return
            }
            sink.yield(.timerFired(id, token: token))
        }
    }

    /// The remote slots held by running plans.
    func remoteSlotsInUse() -> [RemotePool] {
        tracking.values.compactMap { entry in
            guard case .running(.remote(let pool)) = entry.activity else { return nil }
            return pool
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
            case .room, .call: return .roomLanes
            case .independent, .sharedDocument, .accountSecurity, .identityGate, .signatureUploads, .none:
                return .otherSerialLanes
            }
        }
    }
}
