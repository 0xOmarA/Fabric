package import FabricCore
internal import FabricPresentation
package import FabricStore
internal import FabricSync
internal import os

/// The shown account's `m.recent_emoji` (`recent_emoji.md`), followed while the window shows the account, for the
/// reactions the hover bar and the reaction picker offer first (DESIGN.md C50, C51, `RecentReactions`).
///
/// Once started it reads the document at once and again after each commit that changed account data, where the send
/// path's recent-emoji edits and sync's echo of them land, and hands each read's last-used order (`RecentEmojiOrder`)
/// to `changed`. A read that fails keeps what was handed before. Its reader counts in the account feed's census, so a
/// scene at rest has read every change.
///
/// ```swift
/// let follower = AccountRecentEmoji(account: surface.key, readers: surface.readers, feed: surface.feed) { recent in
///     reactions.recent = recent
/// }
/// follower.start()
/// ```
@MainActor
package final class AccountRecentEmoji {
    /// The account followed.
    package let account: AccountKey
    /// How many reads ended (tests and diagnostics).
    package private(set) var reads = 0
    /// The reader, counted in the account feed's census.
    private let tasks: ModelTasks
    /// Where the document is stored.
    private let readers: ReaderPool
    /// The account's commits.
    private let feed: ChangeFeed
    /// Hears each read's order, most recently used first.
    private let changed: ([String]) -> Void
    /// Whether the reader runs.
    private var started = false

    /// A follower of `account`'s document in `readers`, which reads it again on `feed`'s account-data commits once
    /// started and hands each order to `changed`.
    package init(account: AccountKey, readers: ReaderPool, feed: ChangeFeed, changed: @escaping ([String]) -> Void) {
        self.account = account
        tasks = ModelTasks(census: feed.census)
        self.readers = readers
        self.feed = feed
        self.changed = changed
    }

    /// Reads the document and follows it; a second start does nothing.
    package func start() {
        guard !started else {
            return
        }
        started = true
        let readers = readers
        let commits = feed.subscribe([.accountData])
        tasks.spawn { [weak self] in
            var wakeups = commits.wakeups.makeAsyncIterator()
            repeat {
                _ = commits.drain()
                let read = await Self.read(readers)
                guard !Task.isCancelled, let self else {
                    return
                }
                self.reads += 1
                if let read {
                    self.changed(read)
                }
            } while await wakeups.next() != nil
        }
    }

    /// Stops following the document (the window shows another account or none); a later start does nothing.
    package func stop() {
        started = true
        tasks.cancelAll()
    }

    /// The reader's tasks still running (tests check it returns to zero once stopped).
    package var runningTasks: Int {
        tasks.count
    }

    /// The document's last-used order; nil when the store cannot be read.
    nonisolated private static func read(_ readers: ReaderPool) async -> [String]? {
        do {
            return try await readers.read { snapshot throws(StoreFailure) in try RecentEmojiOrder.read(in: snapshot).recent }.value
        } catch {
            Log.ui.error("the recent emoji could not be read: \(String(describing: error), privacy: .public)")
            return nil
        }
    }
}
