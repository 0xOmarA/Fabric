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
    static func report(_ readers: ReaderPool) async -> StorageRetentionFacts? {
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
                guard let facts = await Self.report(readers), facts.keepsAll == keep else {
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

/// One account at a time per "Keep all encrypted history" write (C-273): a click while a write runs only changes the
/// newest wanted value, and when the write ends the next one starts only when the store does not hold that value yet, so
/// an older answer never overwrites a newer choice and two writes never race on the server.
@MainActor
final class RetentionChoiceQueue {
    /// Per account, the newest value the user asked for while its write runs.
    private var wanted: [AccountKey: Bool] = [:]

    /// The queue with nothing running.
    init() {}

    /// Records `keep` as `key`'s newest choice; true when the caller starts its write now, false while one runs.
    func request(_ keep: Bool, for key: AccountKey) -> Bool {
        let idle = wanted[key] == nil
        wanted[key] = keep
        return idle
    }

    /// `key`'s write ended with the store holding `stored` (nil when it could not be read) and `failed` when the write was
    /// refused: the next value to write, or nil when the store holds the newest choice, the write failed, or the store is
    /// unknown; then nothing runs for `key`.
    func finished(for key: AccountKey, stored: Bool?, failed: Bool) -> Bool? {
        guard let newest = wanted[key], let stored, !failed, stored != newest else {
            wanted[key] = nil
            return nil
        }
        return newest
    }
}
