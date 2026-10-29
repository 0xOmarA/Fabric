internal import FabricCore
internal import FabricPush
internal import FabricStore
internal import FabricSync

/// The history of highlight and notify decisions (PN 1.7.1 `notify_history`, CR-W7-19): every decision that notifies
/// for a readable message is recorded where it is made, before delivery, focus, age or the catch-up budget decide
/// what the notification itself becomes, so the Mentions list holds a mention whatever became of its notification.
extension LedgerPass {
    /// Records the decision `presentation` for `row`'s event, when it is a message the ledger could read: a clear
    /// event, or an encrypted one once decrypted (an undecryptable envelope's decision is not the event's). Calls,
    /// MatrixRTC notifications and invites are not messages and have no record.
    mutating func recordDecision(
        _ row: CandidateRow, evaluation: LedgerEvaluation, presentation: NotifyPresentation, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        guard row.source == .timeline, let event = row.event, evaluation.role == .message, evaluation.form != .undecryptable,
            case .interned(let roomId) = try txn.identifier(of: row.room)
        else {
            return
        }
        let kind: HistoryKind =
            switch presentation.highlight {
            case .highlight: .highlight
            case .plain: .notify
            }
        try HistoryStore.record(event, room: row.room, roomId: roomId, thread: row.threadRoot, kind: kind, in: &txn)
    }

    /// Evaluates `row`'s stored event and records its decision when it notifies for a readable message: for a
    /// candidate settled without evaluating it (too old when its catch-up response was ranked), or settled while its
    /// event was undecryptable and now decrypted (a closed candidate the re-evaluation does not reach).
    mutating func recordEvaluated(_ row: CandidateRow, event: StoredEvent, sender: UserId, roomId: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let facts = try facts(of: row.room, in: txn)
        guard
            let evaluation = try LedgerEvaluation.evaluate(
                event, roomId: roomId, sender: sender, account: account, roomFacts: facts, plaintext: configuration.plaintext,
                ownUser: configuration.account, in: txn),
            let presentation = evaluation.provisionalPresentation
        else {
            return
        }
        try recordDecision(row, evaluation: evaluation, presentation: presentation, in: &txn)
    }

    /// Records the decisions of the room's closed candidates whose events decrypted in this transaction (PN 1.7.1): a
    /// mention that arrived undecryptable and was then too old, read, viewed or delivered with delivery off is a
    /// mention once readable, though its candidate no longer changes. A candidate placed in this transaction was
    /// evaluated readable already, and one closed for a reason that is no decision about the message
    /// (`recordsOnceReadable`) is left out.
    mutating func recordClosedAfterDecryption(subjects: Set<Int64>, room: RoomNid, roomId: RoomId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        for subject in subjects.sorted() {
            guard let row = try txn.query(CandidateQuery.bySubject, Parameters(room.value, subject)).first, row.state.recordsOnceReadable,
                row.source == .timeline, row.arrivalCommit != commit, let event = row.event,
                let stored = try EventReads.event(event, in: txn), case .interned(let sender) = try txn.identifier(of: stored.sender)
            else {
                continue
            }
            try recordEvaluated(row, event: stored, sender: sender, roomId: roomId, in: &txn)
        }
    }
}

extension CandidateState {
    /// Whether a closed candidate's decision is recorded once its event is readable: every closed state but those
    /// that are not a decision about the message (the sender ignored, the user not in the room, the message
    /// redacted); a silent one's evaluation records nothing anyway. An open candidate is re-evaluated instead
    /// (`reevaluate`), so none is recorded here.
    var recordsOnceReadable: Bool {
        switch self {
        case .suppressed(.notApplicable), .suppressed(.redactedBeforeShown), .withdrawn(.redacted), .withdrawn(.senderIgnored),
            .withdrawn(.membershipEnded), .withdrawn(.inviteHidden):
            false
        case .suppressed, .withdrawn:
            true
        case .awaitingDecryption, .awaitingContext, .pendingCatchUp, .placeholderShown, .shown, .summarised:
            false
        }
    }
}
