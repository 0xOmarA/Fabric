package import FabricCore
internal import FabricStrings
package import FabricPresentation
package import FabricRuntime
package import FabricStore
internal import FabricSync
internal import FabricUI
package import Foundation
internal import Synchronization

/// Settings › Sync's source for one account: the history sync's board of the account's current lease
/// (`AccountRuntime.historySync`), each conversation named as the sidebar names it. A tick of the board is read at most
/// once a second, so a sync of three pages at once never makes the page reread the store more often than that.
///
/// ```swift
/// let watch = SyncPageWatch(source: LeaseSyncPageSource(owner: surface.owner, readers: surface.readers, locale: .current, time: time))
/// ```
package final class LeaseSyncPageSource: SyncPageSource {
    /// The account's lease.
    let owner: OwnerAccess
    /// The account's store, for the conversations' names.
    let readers: ReaderPool
    /// The names' locale.
    let locale: Locale
    /// The clock of the pace.
    let time: TimeSource
    /// The pace's clock, opened with the source.
    private let clock: OpenedClock
    /// When the last read started, on the pace's clock.
    private let lastRead = Mutex<Duration?>(nil)

    /// A source over `owner`'s lease, naming conversations from `readers` in `locale`, paced on `time`.
    package init(owner: OwnerAccess, readers: ReaderPool, locale: Locale, time: TimeSource) {
        self.owner = owner
        self.readers = readers
        self.locale = locale
        self.time = time
        clock = OpenedClock.continuous(of: time)
    }

    /// The least time between two reads of the board's progress.
    static let pace = Duration.seconds(1)

    /// The board's progress now with the conversations' names, nil without a lease or when the store cannot be read. The
    /// first read is at once; a later one waits until a second has passed since the read before it.
    package func overview() async -> SyncPageOverview? {
        if let last = lastRead.withLock({ $0 }) {
            let due = last + Self.pace
            let now = clock.elapsed()
            if due > now {
                do {
                    try await clock.sleep(for: due - now)
                } catch {
                    return nil
                }
            }
        }
        let started = clock.elapsed()
        lastRead.withLock { $0 = started }
        guard let runtime = await owner.runtime() else {
            return nil
        }
        let progress: HistorySyncProgress
        do {
            progress = try await runtime.historySync.progress()
        } catch {
            return nil
        }
        let rooms = progress.conversations.map(\.room)
        let locale = locale
        let names = (try? await readers.read { snapshot throws(StoreFailure) in try Self.names(of: rooms, locale: locale, in: snapshot) }.value) ?? [:]
        return Self.overview(of: progress, names: names)
    }

    /// How long the page waits before it looks for a lease again when the account has none in this process yet.
    static let leaseWait = Duration.seconds(5)

    /// The board's ticks for the current lease, waiting for one while the account has none in this process; nil only when
    /// the page goes away while it waits.
    package func changes() async -> TrackedStream<Void>? {
        while !Task.isCancelled {
            if let runtime = await owner.runtime() {
                return runtime.historySync.changes()
            }
            do {
                try await clock.sleep(for: Self.leaseWait)
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Asks the board of the current lease again for each room.
    package func retry(_ rooms: [RoomId]) async {
        guard let board = await owner.runtime()?.historySync else {
            return
        }
        for room in rooms {
            board.retry(room)
        }
    }

    /// The page's overview of the sync's `progress`, each conversation named by `names` (its room ID where the store has
    /// no name).
    package static func overview(of progress: HistorySyncProgress, names: [RoomId: String]) -> SyncPageOverview {
        SyncPageOverview(
            activity: activity(of: progress.state),
            conversations: progress.conversations.map { conversation in
                let remaining: Int? =
                    switch conversation.remaining {
                    case .none: 0
                    case .estimated(let messages): messages
                    case .unknown: nil
                    }
                return SyncPageConversation(
                    room: conversation.room, name: names[conversation.room] ?? L10n.roomTitleUnnamed(), messagesOnDevice: conversation.messagesOnDevice,
                    estimatedRemaining: remaining, state: state(of: conversation.status),
                    coveredBack: date(of: conversation.coveredBack))
            })
    }

    /// `instant` as a date, nil for none. A function, not a closure in `overview`'s closure: the nested closure crashed
    /// Swift 6.4's emit-module (2026-11-28).
    static func date(of instant: ServerInstant?) -> Date? {
        guard let instant else {
            return nil
        }
        return Date(timeIntervalSince1970: Double(instant.milliseconds) / 1_000)
    }

    /// The page's activity for the sync's state.
    package static func activity(of state: HistorySyncState) -> SyncPageActivity {
        switch state {
        case .running: .running
        case .paused(.offline): .paused(.offline)
        case .paused(.lowPowerMode): .paused(.lowPowerMode)
        case .paused(.lowBattery): .paused(.lowBattery)
        case .paused(.limitedConnection): .paused(.limitedConnection)
        case .paused(.diskAlmostFull): .paused(.diskAlmostFull)
        case .retrying: .waitingToRetry
        case .complete: .complete
        case .off: .off
        }
    }

    /// The page's state for a conversation's status.
    package static func state(of status: ConversationSyncStatus) -> SyncPageState {
        switch status {
        case .done: .done
        case .inProgress(let fraction): .inProgress(fraction: fraction)
        case .notStarted: .notStarted
        case .failed(.refused): .failed(.refused)
        case .failed(.serverGaveNothing): .failed(.serverGaveNothing)
        case .failed(.storage): .failed(.storage)
        case .failed(.repeatedlyFailed(.connectivity)), .failed(.repeatedlyFailed(.outcomeUnknown)): .failed(.connection)
        case .failed(.repeatedlyFailed(.storageFull)), .failed(.repeatedlyFailed(.storageTransient)): .failed(.storage)
        case .failed(.repeatedlyFailed): .failed(.serverProblem)
        }
    }

    /// Each room's name as the sidebar shows it, where the store has a summary.
    private static func names(of rooms: [RoomId], locale: Locale, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> [RoomId: String] {
        var names: [RoomId: String] = [:]
        for room in rooms {
            if case .summarised(let summary) = try RoomSummaryRead.summary(of: room, in: snapshot) {
                names[room] = RoomListText.title(RoomTitle(summary.displayName, locale: locale), locale: locale)
            }
        }
        return names
    }
}
