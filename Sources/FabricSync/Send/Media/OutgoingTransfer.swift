package import FabricAPI
package import FabricCore

/// The transfer names of the send pipeline's uploads (DC 12.5), kept in FabricSync beside the steps that report under them.
extension TransferID {
    /// The transfer of `part` of the outgoing item `transaction`'s upload (DC 12.5, ES 1.3.8): the one name both the send's
    /// upload steps report under and the window's echo follows on the process's transfer board, so the two never drift.
    ///
    /// ```swift
    /// coordinator.upload(request, progress: .outgoing(item.transaction, part: .original))
    /// ```
    package static func outgoing(_ transaction: TransactionId, part: TransferPart) -> TransferID {
        TransferID(owner: transaction.rawValue, part: part)
    }
}
