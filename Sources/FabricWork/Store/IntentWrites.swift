internal import FabricCore
internal import FabricJSON
internal import FabricStore
internal import os

/// The writes of intent rows shared by creation, the engine and the control operations, so every state
/// change keeps dependencies, watches and change-feed marks consistent (backbone 4.2, DC 5.1, 5.3).
///
/// Visible changes (state, park, failure, success, a new step) mark `outgoing` at the lane's room, or at the
/// account for other lanes, because the outgoing list and "needs your attention" render from intent state;
/// attempt counts, rebases and watches are bookkeeping no projection reads (DC 5.3), except an attempt that starts or
/// ends a wait for the server's rate limit, which the outgoing list shows ("the server asked Fabric to slow down").
enum IntentWrites {
    /// The change-feed marks of a visible change to an intent in `lane`.
    static func visibleEffect(_ lane: StoredLane) -> StatementEffect {
        .changes([.outgoing: [scope(of: lane)]])
    }

    /// Applies a step's transition to a loaded row and reports what the row became.
    static func apply(
        _ transition: StepTransition, to loaded: LoadedIntent, kind: RegisteredKind, kinds: IntentKindRegistry,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> AppliedTransition {
        let header = loaded.header
        switch transition {
        case .next(let step, let payload):
            try advance(header, source: loaded.source, step: step, payload: payload, state: .pending, kind: kind, in: &txn)
            try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
            return .entered(step: step)
        case .nextAfter(let step, let payload, let pause):
            try advance(header, source: loaded.source, step: step, payload: payload, state: .pending, kind: kind, in: &txn)
            try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
            return .paused(step: step, for: pause)
        case .awaitObservation(let step, let payload, let watch):
            try advance(
                header, source: loaded.source, step: step, payload: payload, state: .awaitingObservation, kind: kind,
                in: &txn)
            try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
            try writeWatch(watch, for: header.id, in: &txn)
            return .awaitingObservation
        case .succeeded:
            try succeed(header, retention: kind.behaviour.succeededRetention, in: &txn)
            return .settled(.succeeded)
        case .park(let reason):
            if case .undeclaredUserPark = kind.behaviour.userParking.permission(for: reason) {
                Log.intents.fault(
                    "intent \(header.id, privacy: .public) of a kind that never parks on the user parked for the user")
            }
            try park(header, reason: reason, in: &txn)
            return .settled(.parked(reason))
        case .failed(let reason):
            switch try handling(of: loaded, kind: kind, reason: reason, in: &txn) {
            case .awaitsUser:
                try fail(header, reason: reason, kinds: kinds, in: &txn)
            case .handledByOwner(let discarded):
                try delete(header, kinds: kinds, as: .failure(reason), in: &txn)
                try discard(discarded, kinds: kinds, in: &txn)
            }
            return .settled(.failed(reason))
        }
    }

    /// Who answers a definitive failure (`IntentKind.failing`): the kind, asked with the row's payload; a payload
    /// this build cannot decode (a corrupt row, itself a local fault) stays with the user, so the failure is
    /// still written.
    private static func handling(of loaded: LoadedIntent, kind: RegisteredKind, reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        let payload: ErasedPayload
        do {
            payload = try StepRunner.payload(of: loaded, kind: kind)
        } catch {
            return .awaitsUser
        }
        return try kind.behaviour.failing(payload, because: reason, in: &txn)
    }

    /// Removes the intents a kind's failure owner discarded, as a cancel does: one with frozen bytes, settled
    /// or of a kind this build does not know is left as it is.
    private static func discard(_ ids: [IntentID], kinds: IntentKindRegistry, in txn: inout WriteTransaction) throws(StoreFailure) {
        let control = IntentControl(kinds: kinds)
        for id in ids {
            switch try control.cancel(id, in: &txn) {
            case .cancelled, .noRow: continue
            case .bytesFrozen, .attemptInFlight, .alreadySettled, .notThisBuild:
                Log.intents.notice("intent \(id, privacy: .public) kept: a failure owner discarded it after its bytes froze")
            }
        }
    }

    /// Records success: deletes the row (or keeps it for display) and releases every dependent.
    static func succeed(_ header: IntentHeader, retention: SucceededRetention, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch retention {
        case .delete:
            try AgentCommands.recordEnd(of: header, .afterSuccess, in: &txn)
            try txn.execute(IntentRowStatement.delete, header.id.bytes, effect: visibleEffect(header.lane))
            try txn.execute(DependencyDeleteStatement.ofDependent, header.id.bytes, effect: .bookkeeping)
        case .keepForDisplay:
            try txn.execute(IntentStateStatement.succeeded, header.id.bytes, effect: visibleEffect(header.lane))
        }
        try IntentTransmission.forget(header.id, in: &txn)
        try IntentBound.forget(header.id, in: &txn)
        try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
        try txn.execute(DependencyDeleteStatement.onTarget, header.id.bytes, effect: .bookkeeping)
    }

    /// Parks an intent. A park of a frozen step follows its request's answer (a refusal that needs the user), so the
    /// request left this Mac: its transmission marker goes (`IntentTransmission`).
    static func park(_ header: IntentHeader, reason: ParkReason, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            IntentParkStatement.park, Parameters(StoredReasonText.text(reason.jsonValue()), header.id.bytes),
            effect: visibleEffect(header.lane))
        try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
        try IntentTransmission.forget(header.id, in: &txn)
    }

    /// Parks an intent that waited for a connection past its kind's bound (`ParkReason.noConnection`). Unlike `park`,
    /// it follows no answer, so its transmission marker stays as it is.
    static func hold(_ header: IntentHeader, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            IntentParkStatement.park, Parameters(StoredReasonText.text(ParkReason.noConnection.jsonValue()), header.id.bytes),
            effect: visibleEffect(header.lane))
        try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
    }

    /// Fails an intent for good and parks its `mustSucceedFirst` dependents (DC 5.1).
    static func fail(
        _ header: IntentHeader, reason: TerminalReason, kinds: IntentKindRegistry, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        // A refusal keeps what the server said with its code, which FabricNet kept by the request's trace (C-426).
        let words: UserText? = if case .rejected(let code) = reason { ServerRefusalWords.take(header.trace, code: code.rawValue) } else { nil }
        // An account limit's facts go with its refusal too (C-303), only for that code.
        let limit: RefusalLimit? = if case .rejected(let code) = reason, code.rawValue == "M_USER_LIMIT_EXCEEDED" {
            ServerRefusalLimits.take(header.trace)
        } else {
            nil
        }
        try txn.execute(
            IntentFailStatement.fail, Parameters(StoredReasonText.text(reason.jsonValue(saying: words, limit: limit)), header.id.bytes),
            effect: visibleEffect(header.lane))
        try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
        try IntentTransmission.forget(header.id, in: &txn)
        try IntentBound.forget(header.id, in: &txn)
        try parkDependents(of: header.id, kinds: kinds, in: &txn)
    }

    /// Deletes a cancelled or dismissed intent, or one whose failure its owner took (`deletion` says which), and parks
    /// its `mustSucceedFirst` dependents (DC 5.1, 12.5); an agent command's kept row records how the intent ended, so its
    /// status survives the deletion (agent access 6.3).
    static func delete(_ header: IntentHeader, kinds: IntentKindRegistry, as deletion: IntentDeletion = .removal, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try AgentCommands.recordEnd(of: header, deletion, in: &txn)
        try txn.execute(IntentRowStatement.delete, header.id.bytes, effect: visibleEffect(header.lane))
        try IntentTransmission.forget(header.id, in: &txn)
        try IntentBound.forget(header.id, in: &txn)
        try txn.execute(DependencyDeleteStatement.ofDependent, header.id.bytes, effect: .bookkeeping)
        try txn.execute(WatchDeleteStatement.ofIntent, header.id.bytes, effect: .bookkeeping)
        try parkDependents(of: header.id, kinds: kinds, in: &txn)
    }

    /// Records a failed attempt: the attempt count, the failure class and the step the intent resumes at; one
    /// attempt is now complete, so `mustAttemptFirst` dependents may run (C31). `notSent` says the transport proved no
    /// byte of the request was written, which keeps a frozen intent cancellable (`IntentTransmission`).
    static func recordAttempt(
        _ header: IntentHeader, attempts: Int64, failure: FailureClass, notSent: Bool = false, resumeAt step: String,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        try IntentTransmission.attemptEnded(header.id, notSent: notSent, in: &txn)
        let rateLimited = FailureClassName.rateLimited.rawValue
        let previous = try txn.query(IntentLastFailureQuery.byID, header.id.bytes).first
        let shown = failure.name.rawValue == rateLimited || previous == rateLimited
        try txn.execute(
            IntentAttemptStatement.record, Parameters(attempts, failure.name.rawValue, step, header.id.bytes),
            effect: shown ? visibleEffect(header.lane) : .bookkeeping)
        try releaseAttemptDependents(of: header.id, in: &txn)
    }

    /// Lets `mustAttemptFirst` dependents of an intent run.
    static func releaseAttemptDependents(of id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(
            DependencyDeleteKindStatement.onTarget, Parameters(id.bytes, DependencyKind.mustAttemptFirst),
            effect: .bookkeeping)
    }

    /// Parks every live `mustSucceedFirst` dependent of a failed or cancelled intent with `dependencyFailed`
    /// and releases its `mustAttemptFirst` dependents. A dependent this build does not know is left as it is
    /// (attack R3-INTEGRITY-10); the build that knows it sees the failed dependency.
    static func parkDependents(of id: IntentID, kinds: IntentKindRegistry, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for row in try txn.query(DependentsQuery.of, id.bytes) where row.kind == .mustSucceedFirst {
            guard case .found(let dependent) = try IntentRecords.header(of: row.dependent, in: txn),
                case .known = kinds.compatibility(of: dependent)
            else {
                continue
            }
            switch dependent.state {
            case .pending, .awaitingObservation:
                try park(dependent, reason: .dependencyFailed(id), in: &txn)
            case .parked, .succeeded, .failed, .cancelled:
                continue
            }
        }
        try releaseAttemptDependents(of: id, in: &txn)
    }

    /// Seals a payload envelope for one intent's row.
    static func seal(source: IntentSource, payload: JSONValue, for id: IntentID, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> SealedBlob
    {
        try txn.seal(
            IntentEnvelope(source: source, state: payload).encoded(), column: WorkModule.payloadColumn, rowKey: id.bytes)
    }

    /// Moves a row to a new step and payload at the version the payload names, else the kind's current version.
    private static func advance(
        _ header: IntentHeader, source: IntentSource, step: String, payload: WrittenPayload, state: IntentState,
        kind: RegisteredKind, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let sealed = try seal(source: source, payload: payload.json, for: header.id, in: txn)
        try txn.execute(
            IntentAdvanceStatement.advance,
            Parameters(state, step, kind.versions.written(payload.version).value, sealed, header.id.bytes),
            effect: visibleEffect(header.lane))
        try moveTransmission(of: header, to: step, kind: kind, in: &txn)
    }

    /// The transmission marker on a move from the row's step to `step` (`IntentTransmission`): entering a remote step
    /// whose bytes are frozen from a step whose bytes were not is the freeze, which writes it `clear` (nothing of the
    /// step's request has left yet); leaving a frozen step, whose request was answered or may have been, forgets it.
    private static func moveTransmission(of header: IntentHeader, to step: String, kind: RegisteredKind, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let behaviour = kind.behaviour
        let wasFrozen = behaviour.editability(atStep: header.step) == .bytesFrozen
        let entersFrozenRemote: Bool =
            switch (behaviour.editability(atStep: step), behaviour.placement(ofStep: step)) {
            case (.bytesFrozen, .remote): true
            default: false
            }
        if wasFrozen {
            try IntentTransmission.forget(header.id, in: &txn)
        } else if entersFrozenRemote {
            try IntentTransmission.set(.clear, for: header.id, in: &txn)
        }
    }

    /// Writes the watch rows of an observation (`*` for every commit).
    private static func writeWatch(_ watch: ObservationWatch, for id: IntentID, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        switch watch {
        case .everyCommit:
            try txn.execute(WatchStatement.insert, Parameters(id.bytes, "*", "*"), effect: .bookkeeping)
        case .changes(let changes):
            for change in changes {
                try txn.execute(
                    WatchStatement.insert,
                    Parameters(id.bytes, change.scope.encoded, String(describing: change.kind)), effect: .bookkeeping)
            }
        }
    }

    /// The scope a lane's visible changes are marked at.
    private static func scope(of lane: StoredLane) -> DirtyScope {
        guard case .serial(let text, _) = lane, let key = try? LaneKey(encoded: text) else {
            return .account
        }
        switch key {
        case .room(let room), .call(let room, _), .verification(let room): return .room(room)
        case .sharedDocument, .accountSecurity, .profile, .deviceRenames, .administration, .identityGate, .signatureUploads: return .account
        }
    }
}

/// What a row became after a transition.
enum AppliedTransition: Sendable, Equatable {
    /// Pending at this step.
    case entered(step: String)
    /// Pending at this step, which runs once the pause has passed.
    case paused(step: String, for: Duration)
    /// Awaiting observation.
    case awaitingObservation
    /// Done, parked or failed.
    case settled(IntentOutcome)
}
