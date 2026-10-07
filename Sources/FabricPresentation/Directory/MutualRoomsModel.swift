package import FabricAPI
package import FabricCore
package import FabricStore
package import FabricSync
internal import Observation

/// The profile's "rooms in common" (ES 1.8.1; `mutual_rooms.md`, DC 9.9): what the account store already shows is
/// listed at once, and the server's paged list completes it.
///
/// A room both sources know comes first, then the rooms only the store shows, then the rooms only the server lists
/// (`MutualRooms.merged`). A server that cannot answer leaves the local list in place with that stated, so the
/// profile never shows less than the store knows.
///
/// ```swift
/// let common = MutualRoomsModel(user: bob, source: source)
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
    private let tasks = ModelTasks()
    /// The rooms the store showed.
    private var localRooms: [RoomId] = []
    /// The rooms the server listed so far.
    private var serverRooms: [RoomId] = []
    /// What the profile shows.
    private var storedState = MutualRoomsState.idle
    /// Whether a load is running.
    private var loading = false

    /// A model of the rooms the account shares with `user`.
    package init(user: UserId, source: any MutualRoomsSource) {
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
        serverRooms = []
        let source = source
        let user = user
        tasks.spawn { [weak self] in
            let local: Result<[RoomId], StoreFailure>
            do throws(StoreFailure) {
                local = .success(try await source.local(with: user))
            } catch {
                local = .failure(error)
            }
            self?.loaded(local: local)
            await self?.fetch(from: nil)
        }
    }

    /// Loads the page of the server's list after the one shown.
    package func loadMore() {
        guard !loading, case .shown(let list) = storedState, case .more(_, let next) = list.server else {
            return
        }
        loading = true
        setState(.shown(MutualRoomsList(rooms: list.rooms, server: .loading(total: list.server.total))))
        tasks.spawn { [weak self] in
            await self?.fetch(from: next)
        }
    }

    /// Takes the local list and shows it with the server's list on its way.
    private func loaded(local: Result<[RoomId], StoreFailure>) {
        localRooms = (try? local.get()) ?? []
        setState(.shown(MutualRoomsList(rooms: MutualRooms.merged(local: localRooms, server: []), server: .loading(total: nil))))
    }

    /// Asks the server for the page after `token` and merges it.
    private func fetch(from token: String?) async {
        let result: Result<MutualRoomsPage, NetworkFailure>
        do throws(NetworkFailure) {
            result = .success(try await source.server(with: user, from: token))
        } catch {
            result = .failure(error)
        }
        loading = false
        switch result {
        case .success(let page):
            serverRooms += page.rooms
            let server: MutualServerList = page.next.map { .more(total: page.total, next: $0) } ?? .complete(total: page.total)
            setState(.shown(MutualRoomsList(rooms: MutualRooms.merged(local: localRooms, server: serverRooms), server: server)))
        case .failure(let failure):
            setState(.shown(MutualRoomsList(rooms: MutualRooms.merged(local: localRooms, server: serverRooms), server: .unavailable(RoomPreviewFailure(failure)))))
        }
    }

    /// Replaces the state.
    private func setState(_ state: MutualRoomsState) {
        registrar.withMutation(of: self, keyPath: \.state) {
            storedState = state
        }
    }
}

/// Where the shared rooms come from: the account store and the server.
nonisolated package protocol MutualRoomsSource: Sendable {
    /// The rooms the store shows both users joined to.
    func local(with user: UserId) async throws(StoreFailure) -> [RoomId]
    /// A page of the server's list, after the page that ended at `from`.
    func server(with user: UserId, from: String?) async throws(NetworkFailure) -> MutualRoomsPage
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
    /// The merged list, rooms both sources know first.
    package let rooms: [MutualRoom]
    /// The state of the server's list.
    package let server: MutualServerList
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

    /// The server's count, when it has given one.
    var total: Int64? {
        switch self {
        case .loading(let total): total
        case .complete(let total), .more(let total, _): total
        case .unavailable: nil
        }
    }
}
