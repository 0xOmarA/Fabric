internal import FabricCore
internal import FabricPush
internal import FabricStore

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
}
