import FabricAPI
import FabricCore
import FabricJSON
import FabricPresentation
import FabricProtocol
import FabricStore
import FabricSync
import Foundation
import Synchronization
import Testing

/// The profile's shared rooms (ES 1.8.1, DC 9.9): what the main-actor model shows from the pages its source hands it.
/// The pure directory values (rows, the server field, policy tiles, emote suggestions) are `DirectoryValueTests`, off
/// the main actor.
@MainActor
@Suite
struct DirectoryPresentationTests {
    /// The shared rooms of a profile: the store's rooms are listed before the server answers; the server's pages
    /// then complete them, every row shown keeping its place (a store room the server lists stays where it is, CR-W14-21)
    /// and the server's new rooms following; a next page extends the list.
    @Test func sharedRoomsShowLocalFirstThenMergeServerPages() async throws {
        // Arrange
        let local = try RoomId("!local:example.org")
        let both = try RoomId("!both:example.org")
        let remoteOne = try RoomId("!remote1:example.org")
        let remoteTwo = try RoomId("!remote2:example.org")
        let source = ScriptedMutualRooms(
            local: [local, both],
            pages: [nil: MutualRoomsPage(rooms: [both, remoteOne], total: 4, next: "p2"), "p2": MutualRoomsPage(rooms: [remoteTwo], total: 4, next: nil)])
        let model = MutualRoomsModel(user: try UserId("@alice:example.org"), source: source)

        // Act
        model.load()
        await untilChanged({ model.state.label }, from: "idle")
        await untilChanged({ model.state.label }, from: "loading")
        let firstPage = model.state.label
        model.loadMore()
        await untilChanged({ model.state.label }, from: firstPage)
        await untilChanged({ model.state.label }, from: "loadingMore")

        // Assert
        #expect(firstPage == "more:!local:example.org,!both:example.org,!remote1:example.org")
        #expect(model.state.label == "complete:!local:example.org,!both:example.org,!remote1:example.org,!remote2:example.org")
    }

    /// A server that cannot answer leaves the local list in place and says so, so the profile never shows less than
    /// the store knows.
    @Test func unreachableServerKeepsTheLocalSharedRooms() async throws {
        // Arrange
        let local = try RoomId("!local:example.org")
        let source = ScriptedMutualRooms(local: [local], pages: [:])
        let model = MutualRoomsModel(user: try UserId("@alice:example.org"), source: source)

        // Act
        model.load()
        await untilChanged({ model.state.label }, from: "idle")
        await untilChanged({ model.state.label }, from: "loading")

        // Assert
        #expect(model.state.label == "unavailable(notFound):!local:example.org")
    }
}

/// What the shared-rooms model shows, as a word with the rooms.
extension MutualRoomsState {
    /// The word for the state.
    var label: String {
        switch self {
        case .idle: return "idle"
        case .shown(let list):
            let rooms = list.rooms.map(\.room.rawValue).joined(separator: ",")
            switch list.server {
            case .loading(let total): return total == nil ? "loading" : "loadingMore"
            case .complete: return "complete:\(rooms)"
            case .more: return "more:\(rooms)"
            case .unavailable(let failure): return "unavailable(\(failure.word)):\(rooms)"
            case .notServed: return "notServed:\(rooms)"
            }
        }
    }
}

/// A shared-rooms source scripted with the local rooms and the server's pages by token.
final class ScriptedMutualRooms: MutualRoomsSource {
    /// The rooms the store shows.
    private let local: [RoomId]
    /// The server's pages by the token that asks for them, `nil` for the first.
    private let pages: [String?: MutualRoomsPage]

    /// A source of `local` rooms and `pages`.
    init(local: [RoomId], pages: [String?: MutualRoomsPage]) {
        self.local = local
        self.pages = pages
    }

    /// The scripted local rooms, a complete list.
    func local(with user: UserId) async throws(StoreFailure) -> MutualLocalRooms {
        MutualLocalRooms(rooms: local, coverage: .complete)
    }

    /// The scripted page, or `M_NOT_FOUND` for a token nobody scripted.
    func server(with user: UserId, from: String?) async throws(NetworkFailure) -> MutualRoomsRead {
        guard let page = pages[from] else {
            throw .rejected(.notFound, status: 404)
        }
        return .page(page)
    }
}
