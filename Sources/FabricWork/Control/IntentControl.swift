internal import FabricCore
internal import FabricJSON
package import FabricStore

/// User-driven operations on intents: cancel, retry after a park or failure, and edit (backbone 4.4, DC 12.7).
///
/// The dividing line is persisted, never in memory (attack R2-INTEGRITY-09): a cancel or edit applies in place
/// only while the kind's `editability` at the intent's current step is `.inPlace`, that is while no committed
/// bytes of a request exist; a cancel also applies while the frozen bytes provably never left this Mac
/// (`IntentTransmission`). Once bytes are frozen otherwise the operation reports `bytesFrozen` and the kind decides the
/// compensating action (an `m.replace`, a redaction with consent). Every operation runs inside a fenced
/// transaction, so it is serialised with the engine's own steps: an edit that commits first is what a freezing
/// step reads, and a freeze that commits first turns the edit into `bytesFrozen`. Command handlers call these
/// inside the import transaction; `IntentEngine` offers the same operations in their own transactions.
package struct IntentControl: Sendable {
    /// The registered kinds.
    private let kinds: IntentKindRegistry

    /// Control over the runtime's kinds.
    package init(kinds: IntentKindRegistry) {
        self.kinds = kinds
    }

    /// Cancels an intent that has no frozen bytes, or whose frozen bytes never left this Mac (every attempt ended
    /// before a byte of its request was written, `IntentTransmission`); a failed intent is always dismissed. Its
    /// `mustSucceedFirst` dependents park with `dependencyFailed`.
    package func cancel(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> CancelOutcome {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn) else {
            return .noRow
        }
        guard case .known(let registered, _) = kinds.compatibility(of: header) else {
            return .notThisBuild
        }
        switch header.state {
        case .succeeded, .cancelled:
            return .alreadySettled
        case .awaitingObservation:
            return .bytesFrozen
        case .pending, .parked:
            if case .inPlace = registered.behaviour.editability(atStep: header.step) {
                break
            }
            switch try IntentTransmission.state(of: id, in: txn) {
            case .clear: break
            case .armed: return .attemptInFlight
            case nil: return .bytesFrozen
            }
        case .failed:
            break
        }
        try IntentWrites.delete(header, kinds: kinds, in: &txn)
        return .cancelled
    }

    /// Cancels as `cancel` does, and also removes an intent parked `accountRestricted` whatever its step's
    /// editability (CR-W12-72): the server refused its latest request with a lock or a suspension, so, like a failed
    /// intent, it is dismissed once its owner showed the refusal, and its lane is free; another attempt is a new intent.
    package func dismiss(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> CancelOutcome {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .parked = header.state,
            case .known(let reason) = header.parkReason, reason == .accountRestricted || reason == .noConnection
        else {
            return try cancel(id, in: &txn)
        }
        guard case .known = kinds.compatibility(of: header) else {
            return .notThisBuild
        }
        try IntentWrites.delete(header, kinds: kinds, in: &txn)
        return .cancelled
    }

    /// Cancels as `cancel` does, and also removes a pending intent that a live row of its serial lane is ahead of,
    /// whatever its step's editability (CR-W5-21): the engine starts only a lane's head, and a row written later never
    /// moves ahead of one written before it, so such an intent never sent anything (4.4: an item waiting behind another
    /// item has no frozen bytes). A user's Cancel of a departure queued behind another account operation removes it this
    /// way (EI 1.34, CR-W14-25), so it never sends later.
    package func withdraw(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> CancelOutcome {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .pending = header.state,
            case .serial(let lane, let position) = header.lane,
            !(try txn.query(IntentLaneAheadQuery.ahead, Parameters(lane, position)).isEmpty)
        else {
            return try cancel(id, in: &txn)
        }
        guard case .known = kinds.compatibility(of: header) else {
            return .notThisBuild
        }
        try IntentWrites.delete(header, kinds: kinds, in: &txn)
        return .cancelled
    }

    /// Puts a parked or failed intent back to pending with its attempts reset (the user's "retry").
    package func reopen(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> ReopenOutcome {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn) else {
            return .noRow
        }
        guard case .known = kinds.compatibility(of: header) else {
            return .notThisBuild
        }
        switch header.state {
        case .pending, .awaitingObservation, .succeeded, .cancelled:
            return .notWaitingForTheUser
        case .failed:
            if let holder = try txn.query(IntentLiveKeyQuery.holder, header.key.bytes).first,
                holder != header.id.bytes
            {
                return .supersededBySuccessor(try Self.storedID(holder))
            }
        case .parked:
            break
        }
        try txn.execute(IntentStateStatement.reopen, id.bytes, effect: IntentWrites.visibleEffect(header.lane))
        if case .known(let registered, _) = kinds.compatibility(of: header), registered.behaviour.connectivityBound(of: header.lane) != nil {
            // Send Now gives the person's send a new bound from now; without the import's clock the engine starts it.
            if let now = IntentWallTime.reading {
                try IntentBound.set(.act(at: now), for: id, in: &txn)
            } else {
                try IntentBound.forget(id, in: &txn)
            }
        }
        return .reopened
    }

    /// Ends a pending or parked intent as failed with `reason`, as its own step would, when the person chose an end its
    /// kind cannot reach by itself (Keep Unencrypted after a failed change of a room's encryption ends what that change
    /// held, DC 9.4): only an intent that `cancel` could take back (nothing of it left this Mac and no attempt is on the
    /// wire), so a request that may have left is never declared failed. Its kind's `failing` runs as for a step's failure.
    /// Answers whether it ended it.
    package func end(_ id: IntentID, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), header.state == .pending || header.state == .parked,
            case .known(let registered, _) = kinds.compatibility(of: header)
        else {
            return false
        }
        let editable: Bool = if case .inPlace = registered.behaviour.editability(atStep: header.step) { true } else { false }
        if !editable {
            guard case .clear? = try IntentTransmission.state(of: id, in: txn) else {
                return false
            }
        }
        guard let loaded = try IntentRecords.load(id, in: txn) else {
            return false
        }
        _ = try IntentWrites.apply(.failed(reason), to: loaded, kind: registered, kinds: kinds, in: &txn)
        return true
    }

    /// Holds a pending intent of a kind with a connectivity bound for the person (`ParkReason.noConnection`): it waited
    /// for a connection past its bound. Its transmission marker stays, so a Delete Message afterwards still knows whether
    /// anything of it left (`cancel`). Answers whether it held it; an intent that moved on, ended or belongs to another
    /// build is left as it is.
    package func hold(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let header) = try IntentRecords.header(of: id, in: txn), case .pending = header.state,
            case .known(let registered, _) = kinds.compatibility(of: header),
            case .hold = registered.behaviour.connectivityBound(of: header.lane)
        else {
            return false
        }
        try IntentWrites.hold(header, in: &txn)
        return true
    }

    /// Drops a pending intent of a kind whose bound drops it (`ConnectivityBound.drop`), a notice that would mean nothing
    /// late, unless its kind keeps it (`IntentKind.staleDisposal`). An intent that moved on or ended is left as it is.
    package func drop(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> StaleDrop {
        guard let loaded = try IntentRecords.load(id, in: txn), case .pending = loaded.header.state,
            case .known(let registered, _) = kinds.compatibility(of: loaded.header),
            case .drop = registered.behaviour.connectivityBound(of: loaded.header.lane)
        else {
            return .notPending
        }
        let payload = try StepRunner.payload(of: loaded, kind: registered)
        guard case .drop = try registered.behaviour.staleDisposal(payload, in: &txn) else {
            return .kept
        }
        try IntentWrites.delete(loaded.header, kinds: kinds, in: &txn)
        return .dropped
    }

    /// Rewrites the payload of an intent that has no frozen bytes; the lane cannot change.
    package func amend<Kind: IntentKind>(
        _ id: IntentID, as kind: Kind.Type, in txn: inout WriteTransaction,
        _ change: (Kind.Payload) -> Kind.Payload
    ) throws(StoreFailure) -> AmendOutcome {
        guard let loaded = try IntentRecords.load(id, in: txn) else {
            return .noRow
        }
        let header = loaded.header
        guard case .known(let registered, _) = kinds.compatibility(of: header), header.kind == Kind.id else {
            return .notThisBuild
        }
        switch header.state {
        case .succeeded, .cancelled, .failed:
            return .alreadySettled
        case .awaitingObservation:
            return .bytesFrozen
        case .pending, .parked:
            guard case .inPlace = registered.behaviour.editability(atStep: header.step) else {
                return .bytesFrozen
            }
        }
        let current: Kind.Payload
        do {
            current = try Kind.decodePayload(loaded.state, version: header.payloadVersion)
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent.payload", defect: .undecodableJSON))
        }
        let edited = change(current)
        guard
            try registered.behaviour.lane(of: ErasedPayload(value: edited))
                == registered.behaviour.lane(of: ErasedPayload(value: current))
        else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "an edit of \(Kind.id) changed its lane"))
        }
        let sealed = try IntentWrites.seal(source: loaded.source, payload: edited.jsonValue(), for: id, in: txn)
        try txn.execute(
            IntentPayloadStatement.rewrite, Parameters(registered.versions.written(edited.writtenPayloadVersion).value, sealed, id.bytes),
            effect: IntentWrites.visibleEffect(header.lane))
        return .applied
    }

    /// Validates stored intent ID bytes.
    private static func storedID(_ bytes: [UInt8]) throws(StoreFailure) -> IntentID {
        do {
            return try IntentID(bytes: bytes)
        } catch {
            throw .corruptRow(RowLocation(module: WorkModule.id, column: "intent_id", defect: .outOfRange))
        }
    }
}

/// The engine's own transactions for the control operations; each wakes the loop afterwards.
extension IntentEngine {
    /// Cancels an intent (see `IntentControl.cancel`); handles of a cancelled intent resolve `cancelled`.
    package func cancel(_ id: IntentID) async throws(StoreFailure) -> CancelOutcome {
        let control = IntentControl(kinds: kinds)
        beginControl(of: id)
        defer { endControl(of: id) }
        let outcome = try await writer.write(.intent(id, TraceID.random()), context: context.context(on: time)) {
            txn throws(StoreFailure) in try control.cancel(id, in: &txn)
        }.value
        if case .cancelled = outcome {
            resolveCancelled(id)
        }
        return outcome
    }

    /// Reopens a parked or failed intent (see `IntentControl.reopen`).
    package func reopen(_ id: IntentID) async throws(StoreFailure) -> ReopenOutcome {
        let control = IntentControl(kinds: kinds)
        let outcome = try await writer.write(.intent(id, TraceID.random()), context: context.context(on: time)) {
            txn throws(StoreFailure) in try control.reopen(id, in: &txn)
        }.value
        poke()
        return outcome
    }

    /// Edits an intent's payload in place (see `IntentControl.amend`).
    package func amend<Kind: IntentKind>(
        _ id: IntentID, as kind: Kind.Type, _ change: @escaping @Sendable (Kind.Payload) -> Kind.Payload
    ) async throws(StoreFailure) -> AmendOutcome {
        let control = IntentControl(kinds: kinds)
        let outcome = try await writer.write(.intent(id, TraceID.random()), context: context.context(on: time)) {
            txn throws(StoreFailure) in try control.amend(id, as: kind, in: &txn, change)
        }.value
        poke()
        return outcome
    }
}

/// What a cancel did.
package enum CancelOutcome: Sendable, Equatable {
    /// The intent was deleted.
    case cancelled
    /// Committed bytes exist and count as possibly delivered; the kind decides the compensating action.
    case bytesFrozen
    /// Committed bytes exist and nothing of them has left this Mac, but a request of them is starting or on the wire
    /// now (`IntentTransmission.State.armed`): asked again once that request ended, a cancel may remove the intent.
    case attemptInFlight
    /// The intent already succeeded or was cancelled.
    case alreadySettled
    /// The row belongs to a newer build's kind, step or version; this build does not touch it.
    case notThisBuild
    /// No such intent.
    case noRow
}

/// What a reopen did.
package enum ReopenOutcome: Sendable, Equatable {
    /// The intent is pending again with its attempts reset.
    case reopened
    /// A newer intent with the same key is live; the failed one stays as it is.
    case supersededBySuccessor(IntentID)
    /// The intent is not parked or failed.
    case notWaitingForTheUser
    /// The row belongs to a newer build; this build does not touch it.
    case notThisBuild
    /// No such intent.
    case noRow
}

/// What an edit did.
package enum AmendOutcome: Sendable, Equatable {
    /// The payload was rewritten in place.
    case applied
    /// Committed bytes exist; the kind decides the compensating action (DC 12.7).
    case bytesFrozen
    /// The intent already succeeded, failed or was cancelled.
    case alreadySettled
    /// The row belongs to a newer build, or to another kind.
    case notThisBuild
    /// No such intent.
    case noRow
}

/// What `IntentControl.drop` did.
package enum StaleDrop: Sendable, Equatable {
    /// The intent was deleted.
    case dropped
    /// Its kind keeps it.
    case kept
    /// It was no longer pending.
    case notPending
}
