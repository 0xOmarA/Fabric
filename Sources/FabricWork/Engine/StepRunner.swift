internal import FabricCore
internal import FabricStore
internal import os

/// Runs one `StepPlan` against the store and the kind (backbone 4.4, DC 5.3, 5.4).
///
/// A local step runs inside one fenced transaction that re-reads the row and its payload, so an edit or cancel
/// committed in between is never overwritten. A remote step reads its committed payload in a reader snapshot,
/// waits for its readiness conditions, issues the one request outside any transaction, and records the outcome
/// in a following transaction that again checks the row is unchanged. Failures go through
/// `RetryPolicy.decide`; the runner never chooses a delay itself.
struct StepRunner: Sendable {
    /// The fenced writer, proof of ownership.
    let writer: FencedWriter
    /// Snapshots for remote steps and observation checks.
    let readers: ReaderPool
    /// The registered kinds, for writes that touch other intents (dependents).
    let kinds: IntentKindRegistry
    /// Path and credential conditions.
    let conditions: any WorkConditions
    /// Backoff jitter.
    let jitter: JitterSource
    /// The context of the engine's transactions.
    let context: WriteContextSource
    /// The engine's clocks, which stamp the transactions of a context without attention facts.
    let time: TimeSource
    /// The owner's gate of requests on the wire, which a retirement's teardown closes (EI 1.34).
    let wire: WireGate

    /// Runs a plan to its completion.
    func perform(_ plan: StepPlan) async -> StepCompletion {
        do {
            switch plan.action {
            case .local:
                return try await runLocal(plan)
            case .freezeThenRemote:
                return try await freezeThenRemote(plan)
            case .remote(let origin):
                return try await runRemote(plan, origin: origin)
            case .verify:
                return try await verifyThenRetry(plan)
            case .checkObservation:
                return try await checkObservation(plan)
            case .observationDeadline:
                return try await readBackObservation(plan)
            }
        } catch {
            return await storeTrouble(error, plan: plan)
        }
    }

    /// Runs a plan as `perform(_:)` does, until `stop` is notified: the plan's task is then cancelled, which closes a
    /// request it has on the wire (FabricNet detaches the caller and cancels its exchange), and the plan's own
    /// completion is awaited so its clean-up (a temporary plaintext's removal, a partial download's settling) has run
    /// when this returns. The engine notifies `stop` only once the intent's row has left the store, so the row a
    /// stopped plan could retry, wait for or advance is gone: such a completion becomes `superseded`, and the stop is logged. A completion that
    /// settled the intent or lost the store's ownership stands, since the plan's commit is what removed the row.
    func perform(_ plan: StepPlan, unless stop: WakeSignal, in activity: Activity) async -> StepCompletion {
        let generation = stop.generation
        return await withTrackedTaskGroup(in: activity, of: StepRace.self) { group in
            group.addTask("work.intent.stepRun") { .finished(await perform(plan)) }
            group.addTask("work.intent.stepStop") {
                await stop.wait(since: generation)
                return .stopped
            }
            var stopped = false
            var completion = StepCompletion.superseded
            while let next = await group.next() {
                switch next {
                case .finished(let finished):
                    completion = finished
                    group.cancelAll()
                case .stopped where !group.isEmpty:
                    stopped = true
                    group.cancelAll()
                case .stopped:
                    break
                }
            }
            guard stopped else {
                return completion
            }
            switch completion {
            case .settled, .ownershipLost:
                return completion
            case .advanced, .awaitingObservation, .retry, .localRetry, .waitForPath, .waitForConnectivity, .waitForCredentials,
                .notObserved, .superseded:
                Log.intents.notice("intent \(plan.header.id, privacy: .public) left the store while its step ran: the step was stopped")
                return .superseded
            }
        }
    }

    /// One local step in one guarded transaction.
    private func runLocal(_ plan: StepPlan) async throws(StoreFailure) -> StepCompletion {
        let kind = plan.kind
        let step = plan.header.step
        let applied = try await writeGuarded(plan) { loaded, txn throws(StoreFailure) in
            let payload = try Self.payload(of: loaded, kind: kind)
            let transition = try kind.behaviour.runLocal(step, payload, in: &txn)
            return try IntentWrites.apply(transition, to: loaded, kind: kind, kinds: kinds, in: &txn)
        }
        return completion(of: applied)
    }

    /// A freezing step runs only when its request can go out at once: after the kind's readiness wait and on a
    /// satisfied path; the remote step follows in the same task (backbone 4.4, attack R2-INTEGRITY-09).
    private func freezeThenRemote(_ plan: StepPlan) async throws(StoreFailure) -> StepCompletion {
        guard case .current(_, let payload) = try await readPayload(plan) else {
            return .superseded
        }
        await plan.kind.behaviour.awaitReadiness(for: plan.header.step, payload)
        guard case .satisfied = conditions.current().path else {
            return .waitForPath(then: .runStep)
        }
        let frozen = try await runLocal(plan)
        guard case .advanced(.preparedHere) = frozen,
            case .found(let header) = try await readers.read({ snapshot throws(StoreFailure) in
                try IntentRecords.header(of: plan.header.id, in: snapshot)
            }).value,
            case .remote = plan.kind.behaviour.placement(ofStep: header.step)
        else {
            return frozen
        }
        let next = StepPlan(header: header, kind: plan.kind, action: .remote(.preparedHere), localAttempt: .first)
        return try await runRemote(next, origin: .preparedHere)
    }

    /// One remote step. When its committed bytes may already have been sent (a restart, a handover, an
    /// earlier attempt, a reopened park), a `.rebaseFrom` kind rebases and a `.requiresVerification` step reads
    /// back first, so a request whose response was lost is never repeated blindly (backbone 4.4, 4.5:
    /// a lost `createRoom` response never creates a second room). Otherwise readiness, one request and its
    /// recording.
    ///
    /// A step whose bytes are frozen runs its request under a `RequestStartGate` that arms its transmission marker
    /// (`IntentTransmission`) right before FabricNet starts the request, after admission: a request held at admission
    /// or cancelled there never counts as having left, and a cancel that removed the row meanwhile stops it.
    private func runRemote(_ plan: StepPlan, origin: RemoteOrigin) async throws(StoreFailure) -> StepCompletion {
        let behaviour = plan.kind.behaviour
        let step = plan.header.step
        guard case .remote(let idempotency, let verification) = behaviour.placement(ofStep: step) else {
            return .superseded
        }
        let start = Self.start(
            of: step, origin: origin, idempotency: idempotency, resumption: behaviour.resumption(ofStep: step))
        switch start {
        case .rebase(let target):
            return try await rebase(plan, to: target)
        case .verifyFirst:
            return try await verifyThenRetry(plan)
        case .send:
            break
        }
        guard case .current(_, let payload) = try await readPayload(plan) else {
            return .superseded
        }
        await behaviour.awaitReadiness(for: step, payload)
        let now = conditions.current()
        guard case .satisfied = now.path else {
            return .waitForPath(then: .runStep)
        }
        let runner = self
        let wire = wire
        let id = plan.header.id
        let frozen = behaviour.editability(atStep: step) == .bytesFrozen
        // The request leaves only while the owner's gate is open, and counts on the wire until this step ends, its
        // outcome recorded: a retirement's teardown starts no request and lets one already out record its answer.
        let gate: @Sendable () async -> Bool = {
            guard wire.admit(id) else {
                return false
            }
            return frozen ? await runner.armTransmission(plan) : true
        }
        defer {
            wire.leave(id)
        }
        let outcome = await RequestStartGate.$current.withValue(gate) {
            await behaviour.runRemote(step, payload, trace: plan.header.trace)
        }
        switch outcome {
        case .response(let response):
            switch verification {
            case .response, .observation:
                return try await record(plan, response: response, payload: payload)
            case .readBack:
                return try await confirmByReadBack(plan, payload: payload, epoch: now.credentials)
            }
        case .failure(let failure):
            return try await handleFailure(
                failure, plan: plan, idempotency: idempotency, epoch: now.credentials, then: .runStep)
        }
    }

    /// The start gate of a frozen step's request (`RequestStartGate`): a `clear` marker becomes `armed`, an `armed` one
    /// (an earlier request of the step that started and never recorded its end) is dropped, since that request may have
    /// left, and no row stays none. False when the row changed or left the store, so the request must not start; a store
    /// that cannot be written also keeps it from starting.
    private func armTransmission(_ plan: StepPlan) async -> Bool {
        let id = plan.header.id
        let step = plan.header.step
        do {
            let read = try await readers.read { snapshot throws(StoreFailure) -> GateReading in
                guard case .found(let header) = try IntentRecords.header(of: id, in: snapshot), Self.matches(header, plan) else {
                    return .rowChanged
                }
                return .marker(try IntentTransmission.state(of: id, in: snapshot))
            }.value
            guard case .marker(let marker) = read else {
                return false
            }
            guard let stored = marker else {
                return true
            }
            let written = try await writeGuarded(plan) { _, txn throws(StoreFailure) in
                switch stored {
                case .clear: try IntentTransmission.set(.armed, for: id, in: &txn)
                case .armed: try IntentTransmission.forget(id, in: &txn)
                }
                return .entered(step: step)
            }
            switch written {
            case .applied: return true
            case .superseded: return false
            }
        } catch {
            Log.intents.error("intent \(id, privacy: .public): its request did not start, the transmission marker could not be written: \(cases: error)")
            return false
        }
    }

    /// A `.readBack` step's request succeeded; the effect counts only once a read-back shows it.
    private func confirmByReadBack(_ plan: StepPlan, payload: ErasedPayload, epoch: CredentialEpoch)
        async throws(StoreFailure) -> StepCompletion
    {
        switch await plan.kind.behaviour.verify(plan.header.step, payload, trace: plan.header.trace) {
        case .present(let response):
            return try await record(plan, response: response, payload: payload)
        case .absent:
            return try await handleFailure(
                .classified(.outcomeUnknown), plan: plan, idempotency: .idempotent, epoch: epoch, then: .runStep)
        case .indeterminate(let failure):
            return try await handleFailure(
                .classified(failure), plan: plan, idempotency: .idempotent, epoch: epoch, then: .runStep)
        }
    }

    /// `verifyThenRetry`: read back first; present records, absent retries per the kind's resumption.
    private func verifyThenRetry(_ plan: StepPlan) async throws(StoreFailure) -> StepCompletion {
        let behaviour = plan.kind.behaviour
        let step = plan.header.step
        guard case .current(_, let payload) = try await readPayload(plan),
            case .remote(let idempotency, _) = behaviour.placement(ofStep: step)
        else {
            return .superseded
        }
        let epoch = conditions.current().credentials
        switch await behaviour.verify(step, payload, trace: plan.header.trace) {
        case .present(let response):
            return try await record(plan, response: response, payload: payload)
        case .absent:
            if case .rebaseFrom(let target) = behaviour.resumption(ofStep: step), target != step {
                return try await rebase(plan, to: target)
            }
            return try await runRemote(plan, origin: .preparedHere)
        case .indeterminate(let failure):
            return try await handleFailure(
                .classified(failure), plan: plan, idempotency: idempotency, epoch: epoch, then: .verifyStep)
        }
    }

    /// Checks an awaited effect on a snapshot; `observed` is recorded in a transaction that checks the row is
    /// still awaiting (DC 5.4; the effects are monotonic, so the snapshot's answer stays true).
    private func checkObservation(_ plan: StepPlan) async throws(StoreFailure) -> StepCompletion {
        let kind = plan.kind
        let header = plan.header
        let state = try await readers.read { snapshot throws(StoreFailure) -> ObservationCheck in
            guard let loaded = try IntentRecords.load(header.id, in: snapshot), Self.matches(loaded.header, plan) else {
                return .superseded
            }
            let payload = try Self.payload(of: loaded, kind: kind)
            switch try kind.behaviour.isObserved(header.step, payload, in: snapshot) {
            case .observed: return .observed
            case .notYet: return .notYet
            }
        }.value
        switch state {
        case .superseded: return .superseded
        case .notYet: return .notObserved
        case .observed: return try await settle(plan, .succeeded)
        }
    }

    /// The observation deadline passed: the kind's read-back decides (backbone 4.4).
    private func readBackObservation(_ plan: StepPlan) async throws(StoreFailure) -> StepCompletion {
        guard case .current(_, let payload) = try await readPayload(plan) else {
            return .superseded
        }
        let epoch = conditions.current().credentials
        switch await plan.kind.behaviour.verify(plan.header.step, payload, trace: plan.header.trace) {
        case .present:
            return try await settle(plan, .succeeded)
        case .absent:
            let id = plan.header.id
            let lane = plan.header.lane
            let reopened = try await writeGuarded(plan) { _, txn throws(StoreFailure) in
                try txn.execute(IntentStateStatement.pending, id.bytes, effect: IntentWrites.visibleEffect(lane))
                try txn.execute(WatchDeleteStatement.ofIntent, id.bytes, effect: .bookkeeping)
                return AppliedTransition.entered(step: plan.header.step)
            }
            return reopened.completion(whenApplied: .advanced(.possiblyAttempted))
        case .indeterminate(let failure):
            return try await handleFailure(
                .classified(failure), plan: plan, idempotency: .idempotent, epoch: epoch, then: .readBackObservation)
        }
    }

    /// Moves a rebase kind back to its rebase step without sending (bookkeeping).
    private func rebase(_ plan: StepPlan, to target: String) async throws(StoreFailure) -> StepCompletion {
        let header = plan.header
        let moved = try await writeGuarded(plan) { _, txn throws(StoreFailure) in
            try txn.execute(
                IntentAttemptStatement.record,
                Parameters(header.attempts, FailureClass.outcomeUnknown.name.rawValue, target, header.id.bytes),
                effect: .bookkeeping)
            return AppliedTransition.entered(step: target)
        }
        Log.intents.info("intent \(header.id, privacy: .public) rebased to \(target, privacy: .public)")
        return moved.completion(whenApplied: .advanced(.preparedHere))
    }

    /// Records a remote response in a guarded transaction; the attempt is complete, so `mustAttemptFirst`
    /// dependents may run (C31). A record that ended the intent (succeeded or failed) lets the kind release what it
    /// kept outside the store once the transaction committed (`IntentKind.recordedEnd`).
    func record(_ plan: StepPlan, response: ErasedResponse, payload: ErasedPayload) async throws(StoreFailure)
        -> StepCompletion
    {
        let kind = plan.kind
        let step = plan.header.step
        let applied = try await writeGuarded(plan) { loaded, txn throws(StoreFailure) in
            let transition = try kind.behaviour.record(step, response, payload, in: &txn)
            try IntentWrites.releaseAttemptDependents(of: loaded.header.id, in: &txn)
            return try IntentWrites.apply(transition, to: loaded, kind: kind, kinds: kinds, in: &txn)
        }
        switch applied {
        case .applied(.settled(.succeeded)), .applied(.settled(.failed)):
            kind.behaviour.recordedEnd(of: step, payload)
        case .applied, .superseded:
            break
        }
        return completion(of: applied)
    }

    /// The payload of the plan's row in a snapshot, unless the row changed.
    private func readPayload(_ plan: StepPlan) async throws(StoreFailure) -> SnapshotPayload {
        let kind = plan.kind
        let id = plan.header.id
        return try await readers.read { snapshot throws(StoreFailure) -> SnapshotPayload in
            guard let loaded = try IntentRecords.load(id, in: snapshot), Self.matches(loaded.header, plan) else {
                return .superseded
            }
            return .current(loaded.header, try Self.payload(of: loaded, kind: kind))
        }.value
    }

    /// Runs `body` in a fenced transaction if the row is still what the plan saw.
    func writeGuarded(
        _ plan: StepPlan,
        _ body: @escaping @Sendable (LoadedIntent, inout WriteTransaction) throws(StoreFailure) -> AppliedTransition
    ) async throws(StoreFailure) -> GuardedWrite {
        try await writer.write(.intent(plan.header.id, plan.header.trace), context: context.context(on: time)) {
            txn throws(StoreFailure) -> GuardedWrite in
            guard let loaded = try IntentRecords.load(plan.header.id, in: txn), Self.matches(loaded.header, plan) else {
                return .superseded
            }
            return .applied(try body(loaded, &txn))
        }.value
    }

    /// The loop's view of a guarded write of a step's transition. The write has committed by now, so this is
    /// where an engine park emits `intent.parked` (backbone 7.5).
    func completion(of write: GuardedWrite) -> StepCompletion {
        switch write {
        case .superseded:
            return .superseded
        case .applied(.entered):
            return .advanced(.preparedHere)
        case .applied(.paused(_, let pause)):
            return .retry(after: pause, then: .runStep)
        case .applied(.awaitingObservation):
            return .awaitingObservation
        case .applied(.settled(let outcome)):
            if case .parked = outcome {
                Signposts.emit(.intentParked)
            }
            return .settled(outcome)
        }
    }

    /// How a remote step starts given who prepared it: bytes prepared here are sent; possibly attempted bytes
    /// are rebased (a `.rebaseFrom` kind with an earlier step), else read back first when a repeat is unsafe
    /// (`.requiresVerification`), else resent.
    private static func start(
        of step: String, origin: RemoteOrigin, idempotency: RequestIdempotency, resumption: ErasedResumption?
    ) -> RemoteStart {
        switch (origin, resumption, idempotency) {
        case (.preparedHere, _, _):
            return .send
        case (.possiblyAttempted, .rebaseFrom(let target), _) where target != step:
            return .rebase(target)
        case (.possiblyAttempted, _, .requiresVerification):
            return .verifyFirst
        case (.possiblyAttempted, _, .idempotent):
            return .send
        }
    }

    /// Whether a stored row is still the one the plan was made for: same state, step and a version this build
    /// reads (a newer build may have advanced it in between).
    static func matches(_ stored: IntentHeader, _ plan: StepPlan) -> Bool {
        stored.state == plan.header.state && stored.step == plan.header.step
            && plan.kind.versions.reads(stored.payloadVersion)
    }

    /// Decodes a loaded row's payload; a known version that does not decode is an unreadable row.
    static func payload(of loaded: LoadedIntent, kind: RegisteredKind) throws(StoreFailure) -> ErasedPayload {
        do {
            return try kind.behaviour.decodePayload(loaded.state, version: loaded.header.payloadVersion)
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent.payload", defect: .undecodableJSON))
        }
    }
}

/// Whether a guarded write found the row as planned.
enum GuardedWrite: Sendable {
    /// The row was as planned; the body ran and committed.
    case applied(AppliedTransition)
    /// The row changed; nothing was written.
    case superseded

    /// `whenApplied` if the write ran, otherwise `superseded`.
    func completion(whenApplied completion: StepCompletion) -> StepCompletion {
        switch self {
        case .applied: completion
        case .superseded: .superseded
        }
    }
}

/// Which child of a stoppable plan ended first (`StepRunner.perform(_:unless:in:)`).
private enum StepRace: Sendable {
    /// The plan ran to its completion.
    case finished(StepCompletion)
    /// The engine stopped it: the intent's row left the store.
    case stopped
}

/// How a remote step starts (`StepRunner.start(of:origin:idempotency:resumption:)`).
private enum RemoteStart: Sendable, Equatable {
    /// Issue the request with the committed bytes.
    case send
    /// Read back the effect first: present records, absent sends (`verifyThenRetry`).
    case verifyFirst
    /// Return to this earlier step without sending.
    case rebase(String)
}

/// A row's payload in a snapshot.
enum SnapshotPayload: Sendable {
    /// The row is as planned.
    case current(IntentHeader, ErasedPayload)
    /// The row changed.
    case superseded
}

/// The result of an observation check on a snapshot.
private enum ObservationCheck: Sendable {
    /// The effect is visible.
    case observed
    /// Not yet.
    case notYet
    /// The row changed.
    case superseded
}

/// What the start gate of a frozen step's request read (`StepRunner.armTransmission`).
private enum GateReading: Sendable {
    /// The step's row changed or left the store: the request must not start.
    case rowChanged
    /// The row is as planned, with its transmission marker (`nil` for none).
    case marker(IntentTransmission.State?)
}
