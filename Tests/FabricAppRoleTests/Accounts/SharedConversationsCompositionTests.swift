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
/// No wait has a clock: each test waits on the model's own observation callbacks until no server page is on its way.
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
        let list = await Self.settled(model)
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
    /// reads as not served, so the page shows the conversations on this Mac.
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
        let list = await Self.settled(model)
        let requests = open.scene.transport.count(.get, Self.path)
        await open.close()

        // Assert
        #expect(list?.rooms == [MutualRoom(room: open.rooms[0], source: .local)])
        #expect(list?.showsThisMacOnly == true)
        #expect(requests == 1)
        guard case .notServed = list?.server else {
            Issue.record("the server's part is not marked as not served: \(String(describing: list?.server))")
            return
        }
    }

    /// The list once no server page is on its way, waiting on the model's observation callbacks.
    static func settled(_ model: MutualRoomsModel) async -> MutualRoomsList? {
        while true {
            if case .shown(let list) = model.state {
                switch list.server {
                case .loading: break
                case .complete, .more, .unavailable, .notServed:
                    return list
                }
            }
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                withObservationTracking {
                    _ = model.state
                } onChange: {
                    continuation.resume()
                }
            }
        }
    }
}
