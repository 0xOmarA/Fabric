internal import FabricCore
internal import FabricStore
internal import FabricSync
internal import FabricUI
internal import os

/// Where Storage stands on one account's store, and whether its last "Keep all encrypted history on this Mac" choice
/// could not be recorded.
struct StorageFigure: Sendable, Equatable {
    /// The store's report, or that it is being read or could not be.
    var reading: StorageStoreReading
    /// Whether the last choice could not be recorded (said under the checkbox until the next choice or read).
    var keepFailed: Bool
}

/// Records Storage's "Keep all encrypted history on this Mac" choice and reads it back from the store (third audit
/// ST2): a choice that could not be recorded gives way to the stored one and says so; a recorded one is shown as the
/// store holds it once the owner's import commits it, never only as it was clicked.
///
/// ```swift
/// let figure = await StorageChoiceReadBack(readers: readers, feed: feed).record(true, previous: facts) { try await submit() }
/// ```
struct StorageChoiceReadBack: Sendable {
    /// The account's reader pool.
    let readers: ReaderPool
    /// The account's UI feed, whose commits bring the import.
    let feed: ChangeFeed

    /// The store's report, or nil when it cannot be read (logged).
    static func measure(_ readers: ReaderPool) async -> StorageRetentionFacts? {
        do {
            let report = try await readers.read { snapshot throws(StoreFailure) in try StorageReport.measure(in: snapshot) }.value
            return StorageRetentionFacts(
                usedBytes: report.space.live.value, encryptedBytes: report.encryptedEventBytes.value,
                keepsAll: report.record.settings.encryptedHistory == .keptAll, budgetBytes: report.record.settings.budget.value)
        } catch {
            Log.ui.error("the storage report could not be read: \(cases: error)")
            return nil
        }
    }

    /// Records `keep` through `submit`, then reads the store back at each commit until it holds the choice.
    func record(_ keep: Bool, previous: StorageRetentionFacts, submit: @Sendable () async throws -> Void) async -> StorageFigure {
        let readers = readers
        let feed = feed
        return await Self.record(keep, previous: previous, submit: submit) {
            await CommitWait.until(feed: feed) { () async -> StorageRetentionFacts? in
                guard let facts = await Self.measure(readers), facts.keepsAll == keep else {
                    return nil
                }
                return facts
            }
        }
    }

    /// `record(_:previous:submit:)` over `readBack`, which returns the store's facts once they hold the choice (nil when
    /// nobody waits any more): a failed submit gives the stored facts back with the failure said; a read-back that ends
    /// unanswered shows the choice as recorded.
    static func record(
        _ keep: Bool, previous: StorageRetentionFacts, submit: @Sendable () async throws -> Void, readBack: @Sendable () async -> StorageRetentionFacts?
    ) async -> StorageFigure {
        do {
            try await submit()
        } catch {
            Log.ui.error("the encrypted history choice could not be recorded: \(cases: error)")
            return StorageFigure(reading: .measured(previous), keepFailed: true)
        }
        let stored = await readBack()
        return StorageFigure(reading: .measured(stored ?? previous.keeping(keep)), keepFailed: false)
    }
}
