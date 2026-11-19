internal import FabricCore
internal import FabricStore
internal import FabricWork
internal import os

/// DC 13.2's decisions for the patch in progress (EI 1.25, 1.28): what a fetched copy, a merge and a
/// read-back mean, shared by the kind's `merge` step and its recording of `fetch` and `verify`.
///
/// A patch whose effect is present is confirmed and the phase moves on. What compensation undoes is not decided
/// here: a program phase records its patches in `facts.planned` when it is entered, before any write leaves,
/// because a write whose response is lost may have landed without ever being confirmed (EI 1.28). A
/// precondition that fails in compensation is a no-op inverse (the other device's state stands); in a program
/// phase the phase's policy decides: compensation and an end, or back to the check the patches were planned from.
struct PatchSteps {
    /// The kind's context.
    let context: IdentityOperationContext

    /// A fetched copy, decided by merging: confirmed when it already shows the patch, parked at `fetch` when an
    /// entry does not decode (so a retry fetches again), otherwise frozen by the next step.
    func fetched(_ copy: DocumentCopy, _ progress: PatchProgress, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard let patch = progress.current else {
            return .failed(.localFault)
        }
        switch context.editing.merge(patch, onto: copy) {
        case .write:
            return .next(.merge, payload.at(.patching(progress.at(.fetched(copy)))))
        case .alreadyApplied:
            return try confirmed(progress, payload, in: &txn)
        case .needsAttention:
            return park(patch)
        case .preconditionFailed:
            return try preconditionFailed(progress, payload, in: &txn)
        }
    }

    /// The merge of the current patch onto its fetched copy.
    func merged(_ progress: PatchProgress, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard let patch = progress.current else {
            return .failed(.localFault)
        }
        guard case .fetched(let copy) = progress.document else {
            return .next(.fetch, payload.at(.patching(progress.at(.unfetched))))
        }
        switch context.editing.merge(patch, onto: copy) {
        case .write(let write):
            return .next(.put, payload.at(.patching(progress.at(.frozen(write)))))
        case .alreadyApplied:
            return try confirmed(progress, payload, in: &txn)
        case .needsAttention:
            return .next(.fetch, payload.at(.patching(progress.at(.unfetched))))
        case .preconditionFailed:
            return try preconditionFailed(progress, payload, in: &txn)
        }
    }

    /// The read-back after a write: confirmed when it shows the patch; otherwise another writer overwrote it.
    /// A check-guarded patch then goes back to its check, which is never skipped, not even by a write that
    /// landed and was overwritten (attack R2-INTEGRITY-10: another device may have reset meanwhile); any other
    /// patch merges again onto this copy. Either way at most five rounds (DC 13.2).
    func verified(_ copy: DocumentCopy, _ progress: PatchProgress, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        guard let patch = progress.current else {
            return .failed(.localFault)
        }
        if context.editing.isApplied(patch, in: copy) {
            return try confirmed(progress, payload, in: &txn)
        }
        if case .main(let step) = OperationFlow.phase(of: payload), case .patches(_, .check(let number), _) = step.phase {
            let overwrites = payload.facts.overwriteRounds + 1
            guard overwrites < Self.roundLimit, let index = OperationFlow.checkIndex(numbered: number, in: payload.kind) else {
                return try OperationFlow(context: context).end(payload, .concurrentEditing, in: &txn)
            }
            return try OperationFlow(context: context).jump(to: index, payload.updatingFacts { $0.overwriteRounds = overwrites }, in: &txn)
        }
        let rounds = progress.rounds + 1
        guard rounds < Self.roundLimit else {
            return try OperationFlow(context: context).end(payload, .concurrentEditing, in: &txn)
        }
        let again = PatchProgress(patches: progress.patches, index: progress.index, document: .fetched(copy), rounds: rounds)
        return .next(.merge, payload.at(.patching(again)))
    }

    /// The current patch's effect is present: the next patch, or the next phase. A confirmed `m.key_backup` flag is the
    /// local backup preference at once (EI 1.27): uploads stop or resume in this transaction, not only when the
    /// document's echo comes back with a sync batch (whose application then finds nothing to change).
    private func confirmed(
        _ progress: PatchProgress, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        if case .some(.keyBackup(let value)) = progress.current {
            try Self.recordPreference(value, in: &txn)
            try context.backupToggles.record(in: txn)
        }
        let advanced = progress.advanced()
        guard advanced.current != nil else {
            return try OperationFlow(context: context).advance(payload, in: &txn)
        }
        return .next(.fetch, payload.at(.patching(advanced)))
    }

    /// The current patch's precondition does not hold.
    private func preconditionFailed(_ progress: PatchProgress, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        switch OperationFlow.phase(of: payload) {
        case .compensation:
            let advanced = progress.advanced()
            guard advanced.current != nil else {
                return try OperationFlow(context: context).advance(payload, in: &txn)
            }
            return .next(.fetch, payload.at(.patching(advanced)))
        case .main(let step):
            switch step.phase {
            case .patches(_, _, .compensate(let end)):
                return try OperationFlow(context: context).compensate(payload, then: end, in: &txn)
            case .patches(_, _, .recheck(let number)):
                let rounds = payload.facts.overwriteRounds + 1
                guard rounds < Self.roundLimit, let index = OperationFlow.checkIndex(numbered: number, in: payload.kind) else {
                    return try OperationFlow(context: context).end(payload, .concurrentEditing, in: &txn)
                }
                Log.identity.notice("secret storage changed since the operation read it; reading it again before writing")
                return try OperationFlow(context: context).jump(to: index, payload.updatingFacts { $0.overwriteRounds = rounds }, in: &txn)
            default:
                return .failed(.localFault)
            }
        case .beyond:
            return .failed(.localFault)
        }
    }

    /// The patch must change an entry the latest copy does not let Fabric decode: the user decides (C22); a
    /// retry fetches again.
    private func park(_ patch: SecretStoragePatch) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        guard let type = try? EventType(patch.document.eventType) else {
            return .failed(.localFault)
        }
        return .park(.documentNeedsAttention(.globalAccountData(type)))
    }

    /// Records the flag an identity operation confirmed on the server as `backup_state.preference`.
    private static func recordPreference(_ value: BackupPreferenceValue, in txn: inout WriteTransaction) throws(StoreFailure) {
        let preference: BackupPreference =
            switch value {
            case .enabled: .enabled
            case .disabled: .disabled
            }
        guard try BackupStateStore.current(in: txn).preference != preference else {
            return
        }
        try BackupStateStore.setPreference(preference, in: &txn)
        Log.backup.info("backup preference set by the user's operation: \(cases: preference)")
    }

    /// The overwritten rounds after which a patch stops (DC 13.2).
    static let roundLimit: Int64 = 5
}
