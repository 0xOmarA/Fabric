package import FabricCore
package import FabricSearch
package import FabricStore

/// The history sync of one account as the Settings page and the window's status read it (owner 2026-11-22: "What
/// channels are done? What channels are not yet done? For the ones which were not completed what's the percentage of
/// their completion?"). Built by `HistorySyncProgressReading` from the store and the sync's live state.
package struct HistorySyncProgress: Sendable, Equatable {
    /// What the sync is doing now.
    package let state: HistorySyncState
    /// Every joined conversation (spaces left out), most recently active first.
    package let conversations: [ConversationSyncProgress]

    /// A progress from its parts.
    package init(state: HistorySyncState, conversations: [ConversationSyncProgress]) {
        self.state = state
        self.conversations = conversations
    }

    /// Overall share done, 0...1: the mean of the conversations' shares (a done conversation counts 1, a failed or not
    /// started one 0); 1 with no conversation.
    package var fractionDone: Double {
        guard !conversations.isEmpty else {
            return 1
        }
        return conversations.map(\.status.fractionDone).reduce(0, +) / Double(conversations.count)
    }

    /// How many conversations are in each status.
    package var counts: HistorySyncCounts {
        var counts = HistorySyncCounts()
        for conversation in conversations {
            switch conversation.status {
            case .done: counts.done += 1
            case .inProgress, .syncingThreads: counts.inProgress += 1
            case .notStarted: counts.notStarted += 1
            case .failed: counts.failed += 1
            }
        }
        return counts
    }
}

/// Conversations per status.
package struct HistorySyncCounts: Sendable, Equatable {
    /// Done.
    package var done = 0
    /// In progress.
    package var inProgress = 0
    /// Not started.
    package var notStarted = 0
    /// Failed.
    package var failed = 0

    /// No conversation counted.
    package init() {}
}

/// What the sync is doing now.
package enum HistorySyncState: Sendable, Equatable {
    /// Pages are being fetched.
    case running
    /// Not fetching, for this reason; it resumes by itself when the reason ends.
    case paused(HistorySyncPauseReason)
    /// Only conversations waiting out a failure's backoff are left; the earliest is due after this long.
    case retrying(after: Duration)
    /// Every joined conversation is done or failed.
    case complete
    /// The sync does not run in this process (a test copy that did not turn it on, the background agent).
    case off
}

/// Why the sync is paused.
package enum HistorySyncPauseReason: Sendable, Equatable {
    /// No network.
    case offline
    /// Low Power Mode is on.
    case lowPowerMode
    /// On battery below half.
    case lowBattery
    /// A constrained or expensive network (Low Data Mode, a phone's hotspot): older history waits.
    case limitedConnection
    /// Less free disk than the sync's floor.
    case diskAlmostFull
}

/// One conversation's history on this Mac.
package struct ConversationSyncProgress: Sendable, Equatable, Identifiable {
    /// The room.
    package let room: RoomId
    /// Messages of it stored on this Mac (search's counted messages: indexed, waiting for indexing or keys, unindexable).
    package let messagesOnDevice: Int
    /// Whether its history on this Mac reaches its beginning.
    package let beginning: HistoryBeginning
    /// Origin time of the oldest message with nothing missing between it and the newest; nil when none is stored.
    package let coveredBack: ServerInstant?
    /// What is left to fetch, estimated.
    package let remaining: HistoryRemaining
    /// Done, in progress with a share, not started, or failed.
    package let status: ConversationSyncStatus

    /// The room.
    package var id: RoomId { room }

    /// A conversation's progress from its parts.
    package init(
        room: RoomId, messagesOnDevice: Int, beginning: HistoryBeginning, coveredBack: ServerInstant?, remaining: HistoryRemaining,
        status: ConversationSyncStatus
    ) {
        self.room = room
        self.messagesOnDevice = messagesOnDevice
        self.beginning = beginning
        self.coveredBack = coveredBack
        self.remaining = remaining
        self.status = status
    }
}

/// Whether a conversation's history reaches its beginning.
package enum HistoryBeginning: Sendable, Equatable {
    /// Reached: the room's first event, or the oldest event the person may read.
    case reached(SearchedHistoryEnd)
    /// Not reached yet.
    case notReached
}

/// What is left of a conversation's history to fetch.
package enum HistoryRemaining: Sendable, Equatable {
    /// Nothing.
    case none
    /// About this many messages: the stored messages' rate over the span they cover, carried back to the room's creation.
    case estimated(messages: Int)
    /// Not known yet: nothing older than sign-in was fetched, or the room's creation time is not on this Mac.
    case unknown
}

/// A conversation's line on the page.
package enum ConversationSyncStatus: Sendable, Equatable {
    /// Its whole history this Mac may read is here (or kept in search after eviction).
    case done
    /// Share of the room's lifetime covered, 0...1 (from its creation to its latest message; the server gives no count).
    case inProgress(fractionDone: Double)
    /// Room history reached its beginning. These known threads still have gaps to reconcile.
    case syncingThreads(remaining: Int)
    /// Nothing older than what sign-in brought has been fetched.
    case notStarted
    /// Its history could not be fetched; Retry tries again.
    case failed(HistorySyncFailure)

    /// The share this status counts for in the overall figure.
    package var fractionDone: Double {
        switch self {
        case .done: 1
        case .inProgress(let fraction): fraction
        case .syncingThreads: 0.99
        case .notStarted, .failed: 0
        }
    }
}

/// Why a conversation's history could not be fetched.
package enum HistorySyncFailure: Sendable, Equatable {
    /// The server refused it: the person may not read older history here.
    case refused
    /// The server answered three times without older messages ("history unavailable here").
    case serverGaveNothing
    /// Six failed requests in a row (server errors, timeouts, lost connection), the last of this class.
    case repeatedlyFailed(FailureClass)
    /// This Mac could not store it.
    case storage
}

/// How the Settings page and the window's status read and drive the sync. The account runtime's `HistorySyncBoard`
/// implements it; tests and the gallery use a fake.
///
/// ```swift
/// for await _ in source.changes() { let progress = try await source.progress(); ... }
/// ```
package protocol HistorySyncProgressSource: Sendable {
    /// The progress now, read from the store and the sync's live state.
    func progress() async throws(StoreFailure) -> HistorySyncProgress
    /// One element whenever the progress may have changed (a page placed, a state change, a Retry); read `progress()`
    /// after it. Ends when the account's lease ends.
    func changes() -> TrackedStream<Void>
    /// Clears a conversation's failure and puts it at the front of the sync.
    func retry(_ room: RoomId)
}
