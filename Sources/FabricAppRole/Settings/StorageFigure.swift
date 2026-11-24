internal import FabricCore
internal import FabricStore
internal import FabricSync
internal import FabricUI
internal import os

/// Where Storage stands on one account's store: its report, or that it is being read or could not be. Fabric keeps
/// every message on this Mac (owner 2026-11-23), so the pane only says how much room the account uses.
struct StorageFigure: Sendable, Equatable {
    /// The store's report, or that it is being read or could not be.
    var reading: StorageStoreReading

    /// The store's report, or nil when it cannot be read (logged).
    static func report(_ readers: ReaderPool) async -> StorageRetentionFacts? {
        do {
            let report = try await readers.read { snapshot throws(StoreFailure) in try StorageReport.measure(in: snapshot) }.value
            return StorageRetentionFacts(usedBytes: report.space.live.value, encryptedBytes: report.encryptedEventBytes.value)
        } catch {
            Log.ui.error("the storage report could not be read: \(cases: error)")
            return nil
        }
    }
}
