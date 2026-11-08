internal import FabricCore
internal import FabricNotify
internal import FabricPresentation
package import FabricStore
internal import os

/// The account's "Send read receipts" choice in Settings (`notify_prefs.receipt_visibility`), followed while its session
/// lives, for what must know it at once: whether a conversation never switched sends typing notifications. Settings'
/// checkbox covers typing notifications too, and so does each conversation's Send Read Receipts switch, which overrides
/// it (DESIGN.md 3.13.2, [D17]).
///
/// It reads the choice once at once and again after each commit that changed the notification ledger's preferences,
/// where Settings writes it. Until the first read ends the choice is unknown, and `sendsPublic` is nil: a caller that
/// must send nothing it was not allowed to treats unknown as private.
///
/// ```swift
/// let choice = AccountReceiptChoice(readers: surface.readers, feed: surface.feed)
/// composing.sendsTyping = { room in conversations.value(.readReceipts, of: room, account: key) ?? choice.sendsPublic ?? false }
/// ```
@MainActor
package final class AccountReceiptChoice {
    /// Whether the account sends public read receipts, as last read; nil until the first read ends, or while the store
    /// cannot be read.
    package private(set) var sendsPublic: Bool?
    /// How many times the choice was read (tests and diagnostics).
    package private(set) var reads = 0
    /// The reader, counted in the account feed's census, so a scene at rest has read every change.
    private let tasks: ModelTasks

    /// Follows the choice stored in `readers`, reading it again on `feed`'s ledger commits.
    package init(readers: ReaderPool, feed: ChangeFeed) {
        tasks = ModelTasks(census: feed.census)
        let commits = feed.subscribe([.notificationLedger])
        tasks.spawn { [weak self] in
            var wakeups = commits.wakeups.makeAsyncIterator()
            repeat {
                _ = commits.drain()
                let read = await Self.read(readers)
                guard !Task.isCancelled, let self else {
                    return
                }
                self.reads += 1
                self.sendsPublic = read
            } while await wakeups.next() != nil
        }
    }

    /// The stored choice: true for public receipts; nil when the store cannot be read.
    nonisolated private static func read(_ readers: ReaderPool) async -> Bool? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try LedgerPreferences.read(in: snapshot).receipts == .publicReceipt }.value
        } catch {
            Log.ui.error("the receipt choice could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
