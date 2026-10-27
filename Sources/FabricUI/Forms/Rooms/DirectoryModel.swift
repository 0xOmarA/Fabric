package import FabricCore
package import FabricPresentation
package import FabricSync
internal import Foundation

/// One room of a server's public directory.
nonisolated package struct PublicRoomSummary: Sendable, Equatable {
    /// The room.
    package let id: RoomId
    /// Its name, when it has one.
    package let name: UserText?
    /// Its topic, when it has one.
    package let topic: UserText?
    /// Its canonical address, when it has one.
    package let alias: RoomAlias?
    /// How many members it has.
    package let memberCount: Int
    /// Whether anyone can read it without joining.
    package let worldReadable: Bool
    /// What the directory says of guests (`guest_can_join`), which words a guest's refused join (ES 1.4.7).
    package let guestAccess: KnownGuestAccess

    /// A summary of its parts; the directory's `guest_can_join` is `guestAccess`, unknown unless given.
    package init(
        id: RoomId, name: UserText?, topic: UserText?, alias: RoomAlias?, memberCount: Int, worldReadable: Bool,
        guestAccess: KnownGuestAccess = .otherOrUnknown
    ) {
        self.id = id
        self.name = name
        self.topic = topic
        self.alias = alias
        self.memberCount = memberCount
        self.worldReadable = worldReadable
        self.guestAccess = guestAccess
    }
}

/// What the user searches for and where.
nonisolated package struct DirectoryQuery: Sendable, Equatable {
    /// The words; empty lists everything.
    package let text: String
    /// The server whose directory is searched; the user's own homeserver when `nil`.
    package let server: ServerName?

    /// A query of its parts.
    package init(text: String, server: ServerName?) {
        self.text = text
        self.server = server
    }
}

/// One page of results.
nonisolated package struct DirectoryPage: Sendable, Equatable {
    /// The rooms of the page.
    package let rooms: [PublicRoomSummary]
    /// The token of the next page, absent on the last page.
    package let nextBatch: String?

    /// A page of its parts.
    package init(rooms: [PublicRoomSummary], nextBatch: String?) {
        self.rooms = rooms
        self.nextBatch = nextBatch
    }
}

/// The answer to a directory search.
nonisolated package enum DirectoryAnswer: Sendable, Equatable {
    /// A page of results.
    case page(DirectoryPage)
    /// The search failed.
    case failed(RoomAdminFailure)
    /// The server refused to show a guest the directory, which it reads without a token (ES 1.4.7, 1.2.7): the read's
    /// own failure, never a session problem.
    case hiddenFromGuests(ServerName)
}

/// The answer to a join.
nonisolated package enum JoinAnswer: Sendable, Equatable {
    /// The user is in the room.
    case joined
    /// The join is queued with the room's other work and will complete by itself.
    case queued
    /// It was refused or failed.
    case failed(RoomAdminFailure)
    /// The server refused it, worded for the account's access (ES 1.4.7).
    case refused(JoinRefusal)
}

/// Searches a server's public directory and joins what the user finds.
nonisolated package protocol RoomDirectorySearching: Sendable {
    /// One page of the results of `query`, after the page that ended at `since`.
    func search(_ query: DirectoryQuery, since: String?) async -> DirectoryAnswer
    /// Joins `room`, routing through `server` when given.
    func join(_ room: PublicRoomSummary, via server: ServerName?) async -> JoinAnswer
}

/// What the directory shows is doing.
nonisolated package enum DirectoryActivity: Sendable, Equatable {
    /// Nothing runs.
    case idle
    /// The first page of a search is on its way.
    case searching
    /// A further page is on its way.
    case loadingMore
    /// A join of this room is on its way.
    case joining(RoomId)
}

/// What went wrong or slow.
nonisolated package enum DirectoryNotice: Sendable, Equatable {
    /// The search or the join failed.
    case failed(RoomAdminFailure)
    /// No answer in time.
    case timedOut
    /// The server does not show its directory to guests: "<server> doesn't show its room directory to guests."
    case hiddenFromGuests(ServerName)
    /// The join was refused, worded for the account's access.
    case joinRefused(JoinRefusal)
    /// The account is not offered this (a guest's search terms, ES 1.4.7); nothing was asked.
    case needsFullAccount(AccountAction)
}

/// What the directory form shows.
nonisolated package struct DirectoryState: Sendable, Equatable {
    /// The search the results belong to.
    package let query: DirectoryQuery?
    /// The rooms found so far.
    package let rooms: [PublicRoomSummary]
    /// Whether a further page exists.
    package let hasMore: Bool
    /// The rooms the user joined or queued from this list.
    package let joined: Set<RoomId>
    /// What runs.
    package let activity: DirectoryActivity
    /// What went wrong with the last action.
    package let notice: DirectoryNotice?
}

/// The model of the room directory (ES 1.8.1): search with paging, and join. A newer search makes the earlier one
/// stale, so results of an older query never appear under a newer one (the query sequence rule of ES 1.8.11).
///
/// ```swift
/// model.search(text: "swift", server: nil)
/// model.loadMore()
/// model.join(room)
/// ```
package final class DirectoryModel: StateModel<DirectoryState> {
    /// How long a request may take before the form says so.
    package static let limit = Duration.seconds(30)

    /// The directory.
    private let directory: any RoomDirectorySearching
    /// What the account may do: a guest lists the directory but cannot search it with terms (ES 1.4.7).
    private let capabilities: LiveCapabilities
    /// Bounds searches.
    private let searches: AttemptRunner<DirectoryAnswer>
    /// Bounds joins.
    private let joins: AttemptRunner<JoinAnswer>
    /// The token of the next page.
    private var nextBatch: String?

    /// A form searching through `directory`, for an account of `capabilities` (a full account's unless said otherwise).
    package init(
        directory: any RoomDirectorySearching, capabilities: LiveCapabilities = LiveCapabilities(.member), clock: any Clock<Duration> = ContinuousClock()
    ) {
        self.directory = directory
        self.capabilities = capabilities
        searches = AttemptRunner(clock: clock)
        joins = AttemptRunner(clock: clock)
        super.init(DirectoryState(query: nil, rooms: [], hasMore: false, joined: [], activity: .idle, notice: nil))
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        searches.runningTasks + joins.runningTasks
    }

    /// How many late results were thrown away as stale (tests and diagnostics).
    package var discardedResults: Int {
        searches.discarded + joins.discarded
    }

    /// Starts a search; whatever ran before is stale. Search terms an account is not offered (a guest's) ask
    /// nothing and say so; an empty text lists the directory for every account.
    package func search(text: String, server: ServerName?) {
        let query = DirectoryQuery(text: text.trimmingCharacters(in: .whitespacesAndNewlines), server: server)
        nextBatch = nil
        guard query.text.isEmpty || capabilities.offers(.searchDirectory) else {
            move(
                to: DirectoryState(
                    query: query, rooms: [], hasMore: false, joined: state.joined, activity: .idle, notice: .needsFullAccount(.searchDirectory)))
            return
        }
        move(to: DirectoryState(query: query, rooms: [], hasMore: false, joined: state.joined, activity: .searching, notice: nil))
        fetch(query, since: nil, appending: [])
    }

    /// Loads the next page of the current search.
    package func loadMore() {
        guard let query = state.query, let since = nextBatch, state.activity == .idle else {
            return
        }
        move(to: DirectoryState(query: query, rooms: state.rooms, hasMore: true, joined: state.joined, activity: .loadingMore, notice: nil))
        fetch(query, since: since, appending: state.rooms)
    }

    /// Joins `room`.
    package func join(_ room: PublicRoomSummary) {
        guard state.activity == .idle, !state.joined.contains(room.id) else {
            return
        }
        move(to: DirectoryState(query: state.query, rooms: state.rooms, hasMore: state.hasMore, joined: state.joined, activity: .joining(room.id), notice: nil))
        let directory = directory
        let server = state.query?.server
        joins.start(limit: Self.limit, operation: { await directory.join(room, via: server) }) { [weak self] end in
            guard let self else {
                return
            }
            var joined = state.joined
            var notice: DirectoryNotice?
            switch end {
            case .finished(.joined), .finished(.queued): joined.insert(room.id)
            case .finished(.failed(let failure)): notice = .failed(failure)
            case .finished(.refused(let refusal)): notice = .joinRefused(refusal)
            case .timedOut: notice = .timedOut
            }
            let activity: DirectoryActivity = state.activity == .joining(room.id) ? .idle : state.activity
            move(to: DirectoryState(query: state.query, rooms: state.rooms, hasMore: state.hasMore, joined: joined, activity: activity, notice: notice))
        }
    }

    /// Requests a page and appends it to `earlier`.
    private func fetch(_ query: DirectoryQuery, since: String?, appending earlier: [PublicRoomSummary]) {
        let directory = directory
        searches.start(limit: Self.limit, operation: { await directory.search(query, since: since) }) { [weak self] end in
            guard let self else {
                return
            }
            switch end {
            case .finished(.page(let page)):
                nextBatch = page.nextBatch
                move(
                    to: DirectoryState(
                        query: query, rooms: earlier + page.rooms, hasMore: page.nextBatch != nil, joined: state.joined, activity: .idle, notice: nil))
            case .finished(.failed(let failure)):
                move(to: DirectoryState(query: query, rooms: earlier, hasMore: since != nil, joined: state.joined, activity: .idle, notice: .failed(failure)))
            case .finished(.hiddenFromGuests(let server)):
                move(to: DirectoryState(query: query, rooms: earlier, hasMore: false, joined: state.joined, activity: .idle, notice: .hiddenFromGuests(server)))
            case .timedOut:
                move(to: DirectoryState(query: query, rooms: earlier, hasMore: since != nil, joined: state.joined, activity: .idle, notice: .timedOut))
            }
        }
    }
}
