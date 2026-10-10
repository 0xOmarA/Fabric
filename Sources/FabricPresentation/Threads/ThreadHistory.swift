package import FabricCore
package import FabricSync

/// Where the threads panel asks the server for a room's thread list (DC 8.5, threads_list.yaml): the account's
/// `ThreadLoader` while this process owns the account. The panel lists DC's thread summaries; a thread the store
/// never saw a reply of (it happened before the timeline's history reached it) has no summary, so the panel asks
/// for the server's list when it opens. Each page commits its roots and the replies bundled in them, and the panel's
/// live query shows them; the call itself only says how the request ended.
nonisolated package protocol ThreadHistoryRequesting: Sendable {
    /// Fetches and stores one page of `room`'s thread list, starting at `token` (the most recently active threads
    /// when absent).
    func threadList(of room: RoomId, from token: PaginationToken?) async -> ThreadHistoryResult
}

/// How one thread-list request ended.
nonisolated package enum ThreadHistoryResult: Sendable, Equatable {
    /// The page was stored.
    case stored(FabricSync.ThreadListPage)
    /// Another process owns the account (or the lease is ending): pages are owner work, so nothing was asked; the
    /// panel shows what the store holds and asks again the next time it opens.
    case notOwned
    /// The request or its commit failed.
    case failed(ThreadFillFailure)
}
