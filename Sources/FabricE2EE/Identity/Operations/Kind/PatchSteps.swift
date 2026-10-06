internal import FabricCore
internal import FabricStore
internal import FabricWork

/// DC 13.2's decisions for the patch in progress (EI 1.25, 1.28): what a fetched copy, a merge and a
/// read-back mean, shared by the kind's `merge` step and its recording of `fetch` and `verify`.
///
/// A patch whose effect is present is confirmed and, in a program phase, remembered in `facts.applied` (what
/// compensation undoes); compensation's own patches are never remembered, so its step list cannot shift under
/// it. A precondition that fails in compensation is a no-op inverse (the other device's state stands); in a
/// program phase the phase's policy decides.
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
            return try confirmed(patch, progress, payload, in: &txn)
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
            return try confirmed(patch, progress, payload, in: &txn)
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
            return try confirmed(patch, progress, payload, in: &txn)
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

    /// The current patch's effect is present: the next patch, or the next phase.
    private func confirmed(
        _ patch: SecretStoragePatch, _ progress: PatchProgress, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        var next = payload
        if case .main = payload.position, !payload.facts.applied.contains(patch) {
            next.facts.applied.append(patch)
        }
        let advanced = progress.advanced()
        guard advanced.current != nil else {
            return try OperationFlow(context: context).advance(next, in: &txn)
        }
        return .next(.fetch, next.at(.patching(advanced)))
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
            guard case .patches(_, _, .compensate(let end)) = step.phase else {
                return .failed(.localFault)
            }
            return try OperationFlow(context: context).compensate(payload, then: end, in: &txn)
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

    /// The overwritten rounds after which a patch stops (DC 13.2).
    static let roundLimit: Int64 = 5
}
