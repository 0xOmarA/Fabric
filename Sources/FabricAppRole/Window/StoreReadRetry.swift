internal import FabricCore

/// A read of the account's store that a window shows at once, made again once when it fails (the once-and-order audit's
/// Y-57 and Y-58): a store busy for a moment otherwise left a profile card with the bare user ID and no seal, and the
/// Shared Conversations page with room IDs for names, until something read again.
///
/// ```swift
/// let read = await StoreReadRetry.once { try await readers.read { snapshot throws(StoreFailure) in ... }.value }
/// ```
nonisolated enum StoreReadRetry {
    /// `read`'s value, read once more when the first read failed; nil when both failed, each failure logged.
    static func once<Value: Sendable>(_ read: @Sendable () async throws -> Value) async -> Value? {
        for attempt in 1...2 {
            do {
                return try await read()
            } catch {
                Log.ui.error("a store read the window shows failed, attempt \(attempt): \(cases: error)")
            }
        }
        return nil
    }
}
