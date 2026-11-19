internal import FabricStore
internal import FabricWork

/// Imports `EditOutgoingCommand`.
struct EditOutgoingHandler: CommandHandler {
    /// The payload.
    typealias Payload = EditOutgoingCommand
    /// The shared queue operations.
    let queue: QueueEditing

    /// Edits in place or queues the `m.replace`.
    func handle(_ command: ImportedCommand<EditOutgoingCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try queue.edit(command.payload, context: command.context, in: &txn)
    }
}

/// Imports `CancelOutgoingCommand`.
struct CancelOutgoingHandler: CommandHandler {
    /// The payload.
    typealias Payload = CancelOutgoingCommand
    /// The shared queue operations.
    let queue: QueueEditing

    /// Cancels the item while nothing of it can have reached the server.
    func handle(_ command: ImportedCommand<CancelOutgoingCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try handleReporting(command, in: &txn)
    }

    /// Cancels the item and says whether it could: a cancel that removed nothing ends declined (`preconditionFailed`:
    /// the item is no longer unsent), which the cancel's status reads as `CancelOutgoingCommand.tooLate`. That is an item
    /// that may already have been delivered, and one no longer in the queue: its message came back from the server
    /// (sync took the item out while its send was still being confirmed), or it was already sent or cancelled. The
    /// agent's cancel route then answers the send's own report when the send has ended. A cancel that met a request of
    /// the item on the wire, nothing of it having left before, ends declined with `concurrentEditing`, read as
    /// `CancelOutgoingCommand.inFlight`, which the cancel route asks again once that request ended.
    func handleReporting(_ command: ImportedCommand<CancelOutgoingCommand>, in txn: inout WriteTransaction) throws(StoreFailure) -> ImportEnd {
        switch try queue.cancel(command.payload.item, in: &txn) {
        case .cancelled: .done
        case .declined, .absent: .declined(.preconditionFailed)
        case .inFlight: .declined(.concurrentEditing)
        }
    }
}

/// Imports `RetryOutgoingCommand`.
struct RetryOutgoingHandler: CommandHandler {
    /// The payload.
    typealias Payload = RetryOutgoingCommand
    /// The shared queue operations.
    let queue: QueueEditing

    /// Reopens the item.
    func handle(_ command: ImportedCommand<RetryOutgoingCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try queue.retry(command.payload.item, unencrypted: command.payload.unencrypted, in: &txn)
    }
}

/// Imports `RedactCommand`.
struct RedactHandler: CommandHandler {
    /// The payload.
    typealias Payload = RedactCommand
    /// The shared queue operations.
    let queue: QueueEditing

    /// Cancels an editable item or queues the redaction.
    func handle(_ command: ImportedCommand<RedactCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try queue.redact(command.payload, context: command.context, in: &txn)
    }
}
