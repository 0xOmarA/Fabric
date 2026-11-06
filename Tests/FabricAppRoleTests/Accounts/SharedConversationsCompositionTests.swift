import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNet
import FabricPresentation
import FabricSync
import FabricTestScratchTesting
import Observation
import Testing

/// Shared Conversations through the production composition (R091; ES 1.8.1, `mutual_rooms.md`): the shown account's
/// session vends a `MutualRoomsModel` over the account's store and its directory reader, which asks the scripted
/// homeserver's `GET /mutual_rooms` with the account's credential once the server's `/versions` lists v1.19.
///
/// No wait has a clock: each test settles the scene, woken by the model's observed changes, until no server page is on
/// its way, and fails when the scene comes to rest first.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct SharedConversationsCompositionTests {
    /// The path of the list.
    nonisolated static let path = "/_matrix/client/v1/mutual_rooms"
    /// A room only the server lists.
    nonisolated static let remote = try! RoomId("!b:fabric.test")

    /// The store shows the account and Alice joined to `!room0`; the server lists `!room0` and `!b`, count 2, no next
    /// batch: the model shows `!room0` known to both and `!b` known to the server, with one request carrying Alice's ID
    /// and the account's token.
    @Test func sharedConversationsComeFromTheStoreAndTheServerThroughTheWindow() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.18","v1.19"]}"#)
            scene.transport.answer(.get, Self.path, status: 200, body: #"{"joined":["!room0:fabric.test","!b:fabric.test"],"count":2}"#)
        }
        await open.waitUntilOwned()
        let model = open.session.makeMutualRooms(with: AppScene.alice)

        // Act
        model.load()
        let list = await Self.settled(model, in: open)
        let requests = open.scene.transport.requests(.get, Self.path)
        await open.close()

        // Assert
        #expect(list?.rooms == [MutualRoom(room: open.rooms[0], source: .both), MutualRoom(room: Self.remote, source: .server)])
        #expect(list?.count == 2)
        #expect(requests.count == 1)
        #expect(requests.first?.query("user_id") == AppScene.alice.rawValue)
        #expect(requests.first?.authorization == .bearer(AppScene.accessToken))
    }

    /// The server refuses the list with `M_UNRECOGNIZED` 404: `!room0` stays listed from the store, and the server's part
    /// reads unavailable, so the page says the server did not list them.
    @Test func sharedConversationsKeepTheLocalListWhenTheServerRefuses() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1) { scene, _ in
            scene.transport.answer(.get, "/_matrix/client/versions", status: 200, body: #"{"versions":["v1.19"]}"#)
            scene.transport.answer(.get, Self.path, status: 404, body: #"{"errcode":"M_UNRECOGNIZED","error":"Unrecognized request"}"#)
        }
        await open.waitUntilOwned()
        let model = open.session.makeMutualRooms(with: AppScene.alice)

        // Act
        model.load()
        let list = await Self.settled(model, in: open)
        let requests = open.scene.transport.count(.get, Self.path)
        await open.close()

        // Assert
        #expect(list?.rooms == [MutualRoom(room: open.rooms[0], source: .local)])
        #expect(list?.caption == .serverDidNotList)
        #expect(requests == 1)
        guard case .unavailable = list?.server else {
            Issue.record("the server's part is not marked unavailable: \(String(describing: list?.server))")
            return
        }
    }

    /// The list once no server page is on its way, settling `open`'s scene until it is (the model's observed changes
    /// wake the wait); nil, with the issue recorded, when the scene comes to rest first.
    static func settled(_ model: MutualRoomsModel, in open: OpenWindow) async -> MutualRoomsList? {
        await open.scene.settle { finished(model) != nil }
        return finished(model)
    }

    /// The list `model` shows once no server page is on its way; nil before.
    static func finished(_ model: MutualRoomsModel) -> MutualRoomsList? {
        guard case .shown(let list) = model.state else {
            return nil
        }
        switch list.server {
        case .loading: return nil
        case .complete, .more, .unavailable, .notServed: return list
        }
    }
}
