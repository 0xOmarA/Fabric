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

    /// Cancels the item while it is editable.
    func handle(_ command: ImportedCommand<CancelOutgoingCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        try queue.cancel(command.payload.item, in: &txn)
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
        try queue.retry(command.payload.item, in: &txn)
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
