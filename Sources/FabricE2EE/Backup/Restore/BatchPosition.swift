/// Where one batch of a chunked walk sits (EI 1.27, 1.31): the restore, the key export and the key import
/// all split their work into batches sized for one transaction or one file write, and the batch that ends the
/// walk is the one after which the job records the room done, finishes the file or reports the import.
///
/// A case rather than a flag, so the end of a walk is named where it is decided and matched where it is acted
/// on.
///
/// ```swift
/// let position: BatchPosition = remaining.count <= limit ? .last : .more
/// if case .last = position { try RestoreProgressStore.record(room, ..., state: .done, in: &txn) }
/// ```
package enum BatchPosition: Sendable, Equatable {
    /// More batches follow.
    case more
    /// Nothing follows this batch.
    case last
}
