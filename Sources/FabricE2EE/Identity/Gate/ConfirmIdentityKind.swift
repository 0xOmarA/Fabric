package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.confirmIdentity` (EI 1.7, 1.34): checks this device's server rollback marker against the store and
/// advances it, which confirms the identity gate of this boot session, or retires the store.
///
/// Steps follow DC 13.2 with the typed patch `advanceMarker(storeId, watermark)`: `fetchLatest` reads the
/// marker from the server; `merge` applies the patch for this store at its current custody watermark against
/// that copy, inside the writer, and freezes the content; `put` sends it once; `verify` reads it back and
/// confirms the gate when it shows the patch. The precondition lives in the patch and is evaluated in `merge`
/// against the latest copy: a marker naming another store retires the store (`storeIdentityConflict`), a
/// marker watermark above the store's retires it (`serverAhead`, a restore of store and Keychain together);
/// the `retire` step records that in the registry through `GateRetirementSink` and the intent then fails with
/// `preconditionFailed`, so the gate stays pending and no outbound crypto ever runs on the store.
///
/// A `put` that fails in any way, or that a restart or handover finds possibly sent, resumes at `fetchLatest`
/// (`.rebaseFrom(.fetchLatest)`), so the precondition is re-read and re-checked before any second write
/// (attack R2-INTEGRITY-10's audit); a copy that already shows the patch (the lost response's write landed)
/// confirms without a write. A copy another writer overwrote between our read and our write is merged again,
/// at most five rounds (DC 13.2).
///
/// The kind runs on `.serial(.identityGate)`, an automatic lane of its own, and never parks, so no parked
/// account-security intent can stand in front of it (attack R1-IC-02).
///
/// ```swift
/// try kinds.register(ConfirmIdentityKind(marker: markerEditor, retirements: registryRetirements))
/// ```
package struct ConfirmIdentityKind: IntentKind {
    /// `e2ee.confirmIdentity`.
    package static let id = IntentKindID("e2ee.confirmIdentity")
    /// Outbound crypto waits for it: it must eventually finish.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = ConfirmIdentityStep.fetchLatest
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// The identity gate's own lane.
    package static let permittedLanes: Set<LaneKind> = [.identityGate]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// DC's editor and merge rule for this device's marker.
    private let marker: any RollbackMarkerEditing
    /// Where a retirement is recorded.
    private let retirements: any GateRetirementSink

    /// A kind editing the marker through `marker` and recording retirements through `retirements`.
    package init(marker: any RollbackMarkerEditing, retirements: any GateRetirementSink) {
        self.marker = marker
        self.retirements = retirements
    }

    /// `merge` freezes the write; every other step is one request (or one registry write) confirmed by its
    /// answer, `verify` being the read-back.
    package func placement(of step: ConfirmIdentityStep) -> StepPlacement {
        switch step {
        case .fetchLatest, .put, .verify, .retire: .remote(.idempotent, .response)
        case .merge: .local(.freezesRequest)
        }
    }

    /// The identity gate's lane.
    package func lane(for payload: ConfirmIdentityPayload) -> Lane {
        .serial(.identityGate)
    }

    /// Merges the fetched copy against the store's binding; a payload without a fetched copy fetches first.
    package func runLocal(_ step: ConfirmIdentityStep, _ payload: ConfirmIdentityPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ConfirmIdentityStep, ConfirmIdentityPayload>
    {
        switch (step, payload.stage) {
        case (.merge, .fetched(let latest)):
            return try merge(latest, payload, in: &txn)
        case (.merge, .unfetched), (.merge, .frozen), (.merge, .retiring):
            return .next(.fetchLatest, payload.at(.unfetched))
        case (.fetchLatest, _), (.put, _), (.verify, _), (.retire, _):
            return .failed(.localFault)
        }
    }

    /// One read, the frozen write, or the registry write.
    package func runRemote(_ step: ConfirmIdentityStep, _ payload: ConfirmIdentityPayload, trace: TraceID) async throws(RemoteFailure)
        -> ConfirmIdentityResponse
    {
        switch (step, payload.stage) {
        case (.fetchLatest, _), (.verify, _):
            return .latest(try await marker.fetchLatest(trace: trace))
        case (.put, .frozen(let write, _)):
            try await marker.put(write, trace: trace)
            return .written
        case (.retire, .retiring(let reason)):
            switch await retirements.record(reason) {
            case .recorded: return .retirementRecorded
            case .notRecorded: throw .classified(.storageTransient)
            }
        case (.put, .unfetched), (.put, .fetched), (.put, .retiring), (.retire, .unfetched), (.retire, .fetched), (.retire, .frozen),
            (.merge, _):
            throw .classified(.localFault)
        }
    }

    /// `fetchLatest` hands the copy to `merge`; `put` goes on to `verify`; `verify` confirms on the patch's
    /// effect or merges again onto the copy it read; `retire` ends the intent.
    package func record(
        _ step: ConfirmIdentityStep, _ response: ConfirmIdentityResponse, _ payload: ConfirmIdentityPayload,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<ConfirmIdentityStep, ConfirmIdentityPayload> {
        switch (step, response, payload.stage) {
        case (.fetchLatest, .latest(let latest), _):
            return .next(.merge, payload.at(.fetched(latest)))
        case (.put, .written, .frozen):
            return .next(.verify, payload)
        case (.verify, .latest(let latest), .frozen(_, let advance)):
            guard !marker.isApplied(advance, in: latest) else {
                return try confirm(advance, in: &txn)
            }
            switch payload.rounds.afterOverwrite() {
            case .exhausted:
                Log.identity.error("rollback marker overwritten in every merge round; the identity gate stays pending")
                return .failed(.concurrentEditing)
            case .another(let rounds):
                return .next(.merge, ConfirmIdentityPayload(stage: .fetched(latest), rounds: rounds))
            }
        case (.retire, .retirementRecorded, .retiring):
            return .failed(.preconditionFailed)
        case (.verify, .latest, _), (.put, .written, _), (.retire, .retirementRecorded, _), (.fetchLatest, .written, _),
            (.fetchLatest, .retirementRecorded, _), (.put, .latest, _), (.put, .retirementRecorded, _), (.verify, .written, _),
            (.verify, .retirementRecorded, _), (.retire, .latest, _), (.retire, .written, _), (.merge, _, _):
            return .failed(.localFault)
        }
    }

    /// A definitive rejection of the marker's read or write is broken server or local state: the intent fails
    /// visibly and the gate stays pending until the device bootstrap checklist starts the next confirmation.
    package func interpret(_ rejection: ErrorCode, at step: ConfirmIdentityStep) -> RejectionMeaning {
        Log.identity.fault("rollback marker request rejected: \(rejection.rawValue, privacy: .public); the identity gate stays pending")
        return .failure
    }

    /// Never asked: every remote step is confirmed by its answer, and the read-back is the `verify` step.
    package func verify(_ step: ConfirmIdentityStep, _ payload: ConfirmIdentityPayload, trace: TraceID) async
        -> VerificationOutcome<ConfirmIdentityResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: ConfirmIdentityStep, _ payload: ConfirmIdentityPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The write resumes by fetching and merging again, so its precondition is checked again; reads and the
    /// registry write are simply repeated.
    package func resumption(of step: ConfirmIdentityStep) -> Resumption<ConfirmIdentityStep> {
        switch step {
        case .put, .merge: .rebaseFrom(.fetchLatest)
        case .fetchLatest, .verify, .retire: .resendCommittedBytes
        }
    }

    /// Applies `advanceMarker` for this store at its current watermark to `latest`.
    private func merge(_ latest: MarkerCopy, _ payload: ConfirmIdentityPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ConfirmIdentityStep, ConfirmIdentityPayload>
    {
        guard case .bound(let binding) = try IdentityBindingStore.binding(in: txn), case .bound(let device) = try IdentityBindingStore.device(in: txn)
        else {
            Log.identity.fault("identity confirmation on a store without a binding")
            return .failed(.localFault)
        }
        let advance = MarkerAdvance(store: MarkerStoreIdentity(try txn.storeMeta().storeID), watermark: binding.watermark)
        switch marker.merge(advance, onto: latest) {
        case .write(let write):
            return .next(.put, payload.at(.frozen(write, advance)))
        case .alreadyApplied:
            return try confirm(advance, in: &txn)
        case .preconditionFailed:
            let reason = MarkerRetirement(latest: latest, of: device, store: advance.store)
            Log.identity.notice("rollback marker precondition failed: \(reason.name, privacy: .public); retiring the store")
            return .next(.retire, ConfirmIdentityPayload(stage: .retiring(reason), rounds: payload.rounds))
        }
    }

    /// Confirms the gate: the marker names this store at `advance`'s watermark.
    private func confirm(_ advance: MarkerAdvance, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<ConfirmIdentityStep, ConfirmIdentityPayload>
    {
        try IdentityBindingStore.confirmGate(in: &txn)
        Log.identity.notice("identity gate confirmed at watermark \(advance.watermark.value, privacy: .public)")
        return .succeeded
    }
}
