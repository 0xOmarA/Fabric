package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// `sync.sharedDocumentEdit` (DC 12.1, 13.2, Law 16): a typed patch of one shared server document, written only
/// as "latest copy plus our patch".
///
/// Steps: `fetchLatest` reads the document from the server (never the synced copy, C22); `merge` applies the
/// patch to that copy and freezes the exact request; `put` sends it once; `verify` reads the document again
/// and succeeds when the patch's effect is there. A `put` that fails in any way, or that a restart or handover
/// finds possibly sent, resumes at `fetchLatest` (`resumption = .rebaseFrom(.fetchLatest)`), so frozen bytes are
/// never replayed over another device's later edit (attack R1-IC-07, BB-A27); a fetched copy that already shows
/// the effect (a lost response whose write landed) succeeds without a write. A `verify` that finds the effect
/// gone (another writer overwrote it between our read and our write) merges again onto the copy it read, at
/// most five rounds, then fails with `concurrentEditing`. A patch that must change an entry Fabric cannot
/// decode parks `documentNeedsAttention` at `fetchLatest`, so "replace this entry" (or a retry) merges onto a
/// copy fetched again; a patch whose precondition does not hold fails with `preconditionFailed` and never
/// parks. The local echo (`shared_document_pending`) is deleted when the kind settles the intent.
///
/// The kind is registered once per `SharedDocumentClass`, because user settings are `userVisible` and EI's
/// documents `mustSucceed` (DC 12.1). EI's identity-operation kind does not use this kind: it runs the same
/// sub-steps (`SharedDocumentEditor`, `SharedDocumentMerge`) inside its own steps under its own `resumption`
/// (EI 1.28).
///
/// ```swift
/// var kinds = IntentKindRegistry()
/// try kinds.register(SharedDocumentEditKind<UserDocuments>(editor: editor))
/// try kinds.register(SharedDocumentEditKind<IdentityDocuments>(editor: editor))
/// ```
package struct SharedDocumentEditKind<Documents: SharedDocumentClass>: IntentKind {
    /// The class's kind identifier.
    package static var id: IntentKindID { Documents.kindID }
    /// The class's profile.
    package static var profile: RetryProfile { Documents.profile }
    /// The first step.
    package static var initialStep: SharedDocumentStep { .fetchLatest }
    /// An undecodable entry waits for the user.
    package static var userParking: UserParking { .mayPark }
    /// A room's state documents (its pins, who may do what, its addresses) are the person's act in the room, held after an
    /// hour without a connection; private account data and push rules are not, nor are EI's documents, which must
    /// eventually be written.
    package static func connectivityBound(onKey key: LaneKey) -> ConnectivityBound? {
        guard Documents.kindID == UserDocuments.kindID, case .sharedDocument(.state) = key else {
            return nil
        }
        return ConnectivityBounds.personsAct
    }
    /// The document's serial lane only.
    package static var permittedLanes: Set<LaneKind> { [.sharedDocument] }
    /// The class's payload versions.
    package static var payloadVersions: DeclaredPayloadVersions { Documents.payloadVersions }

    /// The requests.
    private let editor: SharedDocumentEditor

    /// A kind sending through `editor`.
    package init(editor: SharedDocumentEditor) {
        self.editor = editor
    }

    /// The two reads and the write are single requests; `merge` freezes the write's bytes. Every remote step
    /// is confirmed by its response: the `verify` step is the read-back.
    package func placement(of step: SharedDocumentStep) -> StepPlacement {
        switch step {
        case .fetchLatest, .put, .verify: .remote(.idempotent, .response)
        case .merge: .local(.freezesRequest)
        }
    }

    /// The document's lane.
    package func lane(for payload: SharedDocumentEditPayload) -> Lane {
        payload.edit.lane
    }

    /// Merges the fetched copy and freezes the request; a payload without a fetched copy (only after an
    /// amendment) fetches first.
    package func runLocal(_ step: SharedDocumentStep, _ payload: SharedDocumentEditPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SharedDocumentStep, SharedDocumentEditPayload>
    {
        switch (step, payload.stage) {
        case (.merge, .fetched(let latest)):
            return try settle(SharedDocumentMerge.merge(payload.edit, onto: latest, policy: payload.policy), payload, in: &txn) {
                .next(.put, payload.at(.frozen($0)))
            }
        case (.merge, .unfetched), (.merge, .frozen):
            return .next(.fetchLatest, payload.at(.unfetched))
        case (.fetchLatest, _), (.put, _), (.verify, _):
            return .failed(.localFault)
        }
    }

    /// One read or the frozen write.
    package func runRemote(_ step: SharedDocumentStep, _ payload: SharedDocumentEditPayload, trace: TraceID) async throws(RemoteFailure)
        -> SharedDocumentResponse
    {
        switch (step, payload.stage) {
        case (.fetchLatest, _), (.verify, _):
            return .latest(try await editor.fetchLatest(payload.edit.key, trace: trace))
        case (.put, .frozen(let write)):
            try await editor.put(write, to: payload.edit.key, trace: trace)
            return .written
        case (.put, .unfetched), (.put, .fetched), (.merge, _):
            throw .classified(.localFault)
        }
    }

    /// `fetchLatest` decides by merging; `put` goes on to `verify`; `verify` succeeds on the effect, or merges
    /// again onto the copy it read.
    package func record(
        _ step: SharedDocumentStep, _ response: SharedDocumentResponse, _ payload: SharedDocumentEditPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<SharedDocumentStep, SharedDocumentEditPayload> {
        switch (step, response) {
        case (.fetchLatest, .latest(let latest)):
            return try settle(SharedDocumentMerge.merge(payload.edit, onto: latest, policy: payload.policy), payload, in: &txn) { _ in
                .next(.merge, payload.at(.fetched(latest)))
            }
        case (.put, .written):
            return .next(.verify, payload)
        case (.verify, .latest(let latest)):
            let written: SharedDocumentWrite? =
                switch payload.stage {
                case .frozen(let write): write
                case .unfetched, .fetched: nil
                }
            guard !SharedDocumentMerge.isEffectPresent(payload.edit, in: latest, written: written) else {
                return try finish(payload, .succeeded, in: &txn)
            }
            switch payload.rounds.afterOverwrite() {
            case .exhausted:
                return try finish(payload, .failed(.concurrentEditing), in: &txn)
            case .another(let rounds):
                return .next(.merge, payload.overwritten(rounds, base: latest))
            }
        case (.fetchLatest, .written), (.verify, .written), (.put, .latest), (.merge, _):
            return .failed(.localFault)
        }
    }

    /// Every definitive rejection (forbidden, unknown room, a rule that no longer exists) is a failure the user
    /// sees.
    package func interpret(_ rejection: ErrorCode, at step: SharedDocumentStep) -> RejectionMeaning {
        .failure
    }

    /// A refused edit of a document Fabric writes for itself, never at the person's word (`SharedDocumentEdit.isFabricsOwn`:
    /// the direct chats, the recent emoji, the accepted terms), leaves the document's lane at once, with its echo, and
    /// is only logged: nobody asked for it, so nobody is told, and a failed head would hold every later edit of the
    /// document behind it (C54). Every other refused edit stays failed for the window, which says it at its control or
    /// in its health footer and then removes it (`RefusedDocumentEdits`).
    package func failing(_ payload: SharedDocumentEditPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        guard payload.edit.edit.isFabricsOwn else {
            return .awaitsUser
        }
        try SharedDocumentPending.remove(payload.intent, key: payload.edit.key, in: &txn)
        Log.sync.notice("an edit of a document Fabric keeps for itself was refused and dropped: \(cases: reason)")
        return .handledByOwner(discarding: [])
    }

    /// Never asked: every remote step is confirmed by its response, and the read-back is the `verify` step.
    package func verify(_ step: SharedDocumentStep, _ payload: SharedDocumentEditPayload, trace: TraceID) async
        -> VerificationOutcome<SharedDocumentResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: SharedDocumentStep, _ payload: SharedDocumentEditPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The write resumes by fetching and merging again; a read is simply read again.
    package func resumption(of step: SharedDocumentStep) -> Resumption<SharedDocumentStep> {
        switch step {
        case .put, .merge: .rebaseFrom(.fetchLatest)
        case .fetchLatest, .verify: .resendCommittedBytes
        }
    }

    /// Before the write is frozen the edit changes in place ("replace this entry", cancel); after, its bytes
    /// may have landed. A rebase never resends them, so `fetchLatest` counts as before the write again: a
    /// write that landed shows in the next merge as already applied.
    package func editability(at step: SharedDocumentStep) -> Editability {
        switch step {
        case .fetchLatest, .merge: .inPlace
        case .put, .verify: .bytesFrozen
        }
    }

    /// The step result of a merge outcome; `write` continues as `proceed` says.
    private func settle(
        _ outcome: DocumentMergeOutcome, _ payload: SharedDocumentEditPayload, in txn: inout WriteTransaction,
        proceed: (SharedDocumentWrite) -> StepResult<SharedDocumentStep, SharedDocumentEditPayload>
    ) throws(StoreFailure) -> StepResult<SharedDocumentStep, SharedDocumentEditPayload> {
        switch outcome {
        case .write(let write): proceed(write)
        case .alreadyApplied: try finish(payload, .succeeded, in: &txn)
        case .needsAttention(let key): .park(.documentNeedsAttention(key))
        case .preconditionFailed: try finish(payload, .failed(.preconditionFailed), in: &txn)
        }
    }

    /// Ends the intent and deletes its echo in the same transaction.
    private func finish(
        _ payload: SharedDocumentEditPayload, _ result: StepResult<SharedDocumentStep, SharedDocumentEditPayload>,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<SharedDocumentStep, SharedDocumentEditPayload> {
        try SharedDocumentPending.remove(payload.intent, key: payload.edit.key, in: &txn)
        return result
    }
}
