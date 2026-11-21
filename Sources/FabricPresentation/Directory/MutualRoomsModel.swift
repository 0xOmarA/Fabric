package import FabricAPI
package import FabricCore
package import FabricStore
package import FabricSync
internal import Observation

/// The profile's Shared Conversations (ES 1.8.1; `mutual_rooms.md`, DC 9.9; CR-W14-21): what the account store already
/// shows is listed at once, and the server's paged list completes it.
///
/// - Rows already shown keep their place: the store's rooms come first in the order it gave, a room the server then
///   also lists is marked as known to both where it stands, and the rooms only the server lists follow in its order.
/// - The server is asked only when it serves the list (v1.19 or later, and an account allowed to ask, ES 1.4.7); one
///   that does not leaves the store's list alone, and one that cannot answer (`M_UNRECOGNIZED`, an expired `from`, no
///   connection) leaves it in place with that stated, so the profile never shows less than the store knows.
/// - The count is the larger of the server's `count` and the rows shown while pages remain, and the rows shown once the
///   list is complete or the server is out of the picture (`MutualRoomsList.count`).
/// - While some joined room's member list is partial, the store's list may miss a shared room, which the list says
///   (`MutualLocalCoverage.partial`), so the page can caption the store's list alone "Showing conversations on this
///   Mac." (`MutualRoomsList.caption`).
/// - `rooms` keeps arrival order for the open page; `grouped` is DESIGN 3.13.11's order for the next opening: rooms both
///   sources know, then the store's alone, then the server's alone.
///
/// ```swift
/// let common = surface.makeMutualRooms(with: bob, capabilities: capabilities)
/// common.load()
/// ```
package final class MutualRoomsModel: Observable {
    /// The user whose shared rooms are listed.
    package let user: UserId
    /// Where the two lists come from.
    private let source: any MutualRoomsSource
    /// Observation bookkeeping.
    private let registrar = ObservationRegistrar()
    /// The tasks of the loads.
    private let tasks: ModelTasks
    /// The rows shown, in their places.
    private var rows: [MutualRoom] = []
    /// Whether the store's list is complete.
    private var localCoverage = MutualLocalCoverage.complete
    /// What the profile shows.
    private var storedState = MutualRoomsState.idle
    /// Whether a load is running.
    private var loading = false

    /// A model of the rooms the account shares with `user`, its loads counted in `census` (the account's composition's
    /// when the composition vends it, so a load counts in its activity however the profile asked for the model).
    package init(user: UserId, source: any MutualRoomsSource, census: ResourceCensus = .standalone()) {
        tasks = ModelTasks(census: census)
        self.user = user
        self.source = source
    }

    /// What the profile shows.
    package var state: MutualRoomsState {
        registrar.access(self, keyPath: \.state)
        return storedState
    }

    /// The number of tasks still running (tests and diagnostics).
    package var runningTasks: Int {
        tasks.count
    }

    /// Loads the local list and then the server's first page.
    package func load() {
        guard !loading else {
            return
        }
        loading = true
        let source = source
        let user = user
        tasks.spawn { [weak self] in
            let local: Result<MutualLocalRooms, StoreFailure>
            do throws(StoreFailure) {
                local = .success(try await source.local(with: user))
            } catch {
                local = .failure(error)
            }
            self?.loaded(local: local)
            await self?.fetch(from: nil)
        }
    }

    /// Tries the first page again after a failure the server may recover from.
    package func retry() {
        guard case .shown(let list) = storedState, list.server.canRetry else {
            return
        }
        load()
    }

    /// Loads the page of the server's list after the one shown.
    package func loadMore() {
        guard !loading, case .shown(let list) = storedState, case .more(_, let next) = list.server else {
            return
        }
        loading = true
        show(server: .loading(total: list.server.total))
        tasks.spawn { [weak self] in
            await self?.fetch(from: next)
        }
    }

    /// Takes the local list and shows it with the server's list on its way; a store that cannot be read shows none of its
    /// rooms and says its list may be missing some.
    private func loaded(local: Result<MutualLocalRooms, StoreFailure>) {
        let rooms = (try? local.get()) ?? MutualLocalRooms(rooms: [], coverage: .partial)
        rows = MutualRooms.extended([], local: rooms.rooms, server: [])
        localCoverage = rooms.coverage
        show(server: .loading(total: nil))
    }

    /// Asks the server for the page after `token` and adds it to the rows shown.
    private func fetch(from token: String?) async {
        let result: Result<MutualRoomsRead, NetworkFailure>
        do throws(NetworkFailure) {
            result = .success(try await source.server(with: user, from: token))
        } catch {
            result = .failure(error)
        }
        loading = false
        switch result {
        case .success(.page(let page)):
            rows = MutualRooms.extended(rows, local: [], server: page.rooms)
            show(server: page.next.map { .more(total: page.total, next: $0) } ?? .complete(total: page.total))
        case .success(.notServed):
            show(server: .notServed)
        case .failure(let failure):
            show(server: .unavailable(RoomPreviewFailure(failure)))
        }
    }

    /// Shows the rows with `server`'s state.
    private func show(server: MutualServerList) {
        let list = MutualRoomsList(rooms: rows, server: server, local: localCoverage)
        registrar.withMutation(of: self, keyPath: \.state) {
            storedState = .shown(list)
        }
    }
}

/// Where the shared rooms come from: the account store and the server.
nonisolated package protocol MutualRoomsSource: Sendable {
    /// The rooms the store shows both users joined to, and whether that list is complete.
    func local(with user: UserId) async throws(StoreFailure) -> MutualLocalRooms
    /// A page of the server's list after the page that ended at `from`, or that the server does not serve the list.
    func server(with user: UserId, from: String?) async throws(NetworkFailure) -> MutualRoomsRead
}

/// The store's shared rooms.
nonisolated package struct MutualLocalRooms: Sendable, Equatable {
    /// The rooms the store shows both users joined to.
    package let rooms: [RoomId]
    /// Whether the store's list may miss shared rooms.
    package let coverage: MutualLocalCoverage

    /// The store's list from its parts.
    package init(rooms: [RoomId], coverage: MutualLocalCoverage) {
        self.rooms = rooms
        self.coverage = coverage
    }
}

/// What the profile shows of the shared rooms.
package enum MutualRoomsState {
    /// Nothing loaded yet.
    case idle
    /// The rooms, with what is known of the server's list.
    case shown(MutualRoomsList)
}

/// The shared rooms and how far the server's list has been read.
package struct MutualRoomsList {
    /// The rows, each kept in its place once shown.
    package let rooms: [MutualRoom]
    /// The state of the server's list.
    package let server: MutualServerList
    /// Whether the store's list may miss shared rooms.
    package let local: MutualLocalCoverage

    /// The count the page shows: while pages remain (or the first is on its way after one was read), the larger of the
    /// server's `count` and the rows shown; once the list is complete, or when the server does not serve or cannot
    /// answer it, the rows shown. Rows only ever join the list, so with a server whose `count` is its list's length the
    /// count never goes down and never passes the final number.
    package var count: Int64 {
        let shown = Int64(rooms.count)
        switch server {
        case .loading(let total): return max(total ?? 0, shown)
        case .more(let total, _): return max(total, shown)
        case .complete, .unavailable, .notServed: return shown
        }
    }

    /// The rows in DESIGN 3.13.11's grouped order, for the next time the page opens: rooms both sources know, then
    /// those only the store knows, then those only the server lists, each group in the order shown.
    package var grouped: [MutualRoom] {
        rooms.filter { $0.source == .both } + rooms.filter { $0.source == .local } + rooms.filter { $0.source == .server }
    }

    /// The caption under the list (DESIGN 3.13.11): the server's failure while it cannot answer; otherwise, while the
    /// list is the store's alone (no server page yet, or a server without v1.19) and some member list is partial, that
    /// it shows this Mac's conversations; none once the server's answer stands or the store's list is the full answer.
    package var caption: MutualRoomsCaption {
        switch (server, local) {
        case (.unavailable, _): .serverDidNotList
        case (.notServed, .partial), (.loading(total: .none), .partial): .thisMacOnly
        case (.notServed, .complete), (.loading(total: .none), .complete), (.loading(total: .some), _), (.more, _), (.complete, _): .none
        }
    }
}

/// The caption under the Shared Conversations list (DESIGN 3.13.11).
package enum MutualRoomsCaption: Sendable, Equatable {
    /// No caption: the list is the full answer.
    case none
    /// "Showing conversations on this Mac.": the store's list alone, which may miss a conversation.
    case thisMacOnly
    /// "Your server didn't list shared conversations; showing the ones on this Mac." with Try Again.
    case serverDidNotList
}

/// How far the server's list has been read.
package enum MutualServerList {
    /// A page is on its way; the total is known after the first page.
    case loading(total: Int64?)
    /// Every page has been read; the server counts this many rooms in all.
    case complete(total: Int64)
    /// More pages exist after this token.
    case more(total: Int64, next: String)
    /// The server could not answer; the list shows what the store knows.
    case unavailable(RoomPreviewFailure)
    /// The server does not serve the list (no v1.19, or an account that may not ask); the list shows what the store
    /// knows, and nothing was or will be asked.
    case notServed

    /// A retry can recover a failed connection or a refused pagination token.
    package var canRetry: Bool {
        switch self {
        case .unavailable(.unavailable), .unavailable(.refused): true
        case .loading, .more, .complete, .notServed, .unavailable(.notAllowed), .unavailable(.notFound): false
        }
    }

    /// The server's count, when it has given one.
    var total: Int64? {
        switch self {
        case .loading(let total): total
        case .complete(let total), .more(let total, _): total
        case .unavailable, .notServed: nil
        }
    }
}

/// The production source over the account's store and its directory reader (R045, R091): the store's shared rooms and
/// member coverage in one snapshot, and the server's pages through `DirectoryReader.mutualRooms`, which asks only a server
/// advertising v1.19. An account whose capabilities do not offer the list (a guest, ES 1.4.7) sends nothing.
///
/// ```swift
/// let source = DirectoryReaderMutualRooms(reader: directory, readers: pool, account: me, capabilities: capabilities)
/// ```
nonisolated package struct DirectoryReaderMutualRooms: MutualRoomsSource {
    /// The directory reader.
    private let reader: DirectoryReader
    /// The account's snapshots.
    private let readers: any SnapshotReading
    /// The account's user.
    private let account: UserId
    /// What the account may do.
    private let capabilities: AccountCapabilities

    /// A source for `account` over `reader` and `readers`, asking the server only when `capabilities` offer the list.
    package init(reader: DirectoryReader, readers: any SnapshotReading, account: UserId, capabilities: AccountCapabilities) {
        self.reader = reader
        self.readers = readers
        self.account = account
        self.capabilities = capabilities
    }

    /// The store's shared rooms with `user` and whether every joined room's member list is complete.
    package func local(with user: UserId) async throws(StoreFailure) -> MutualLocalRooms {
        let account = account
        return try await readers.read { snapshot throws(StoreFailure) in
            MutualLocalRooms(rooms: try MutualRooms.local(with: user, as: account, in: snapshot), coverage: try MutualRooms.localCoverage(in: snapshot))
        }.value
    }

    /// The server's page, or `notServed` without a request for an account that may not ask.
    package func server(with user: UserId, from: String?) async throws(NetworkFailure) -> MutualRoomsRead {
        guard case .offered = capabilities.availability(of: .mutualRooms) else {
            return .notServed
        }
        return try await reader.mutualRooms(with: user, from: from)
    }
}
