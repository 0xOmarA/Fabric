package import FabricCore

/// Whether the account recorded a send (ES 1.8.6 rule 8): asked when a draft's send began and its deletion never came,
/// so the composer puts the text back only when it was not sent. The app answers from the account's outgoing items (this
/// process's submissions, the inbox, the store's rows) and the events the store linked to their transaction.
nonisolated package protocol SentTransactionReading: Sendable {
    /// What the account's stored state says of `transaction` in `room`.
    func sentState(of transaction: TransactionId, in room: RoomId) async -> SentTransactionState
}

/// What the account's stored state says of a send.
nonisolated package enum SentTransactionState: Sendable, Equatable {
    /// It was recorded: it is on its way, sent or refused.
    case recorded
    /// It was never recorded.
    case notRecorded
    /// The stored state cannot be read now.
    case unknown
}

/// A composer with no account to ask (tests that never send, New Message before its conversation): nothing is known, so
/// a draft whose send began is kept and not shown.
nonisolated package struct NoSentTransactions: SentTransactionReading {
    /// Nothing to ask.
    package init() {}

    /// Unknown.
    package func sentState(of transaction: TransactionId, in room: RoomId) async -> SentTransactionState {
        .unknown
    }
}
