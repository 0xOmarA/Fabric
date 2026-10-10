import FabricAPI
import FabricAccount
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Ignored users composed into the production app (DC 9.9 "Ignored users", `ignore_users.md`): the shown account's
/// sync loop receives `m.ignored_user_list` from the homeserver, and the window's open timeline hides the ignored
/// sender's stored messages and shows them again when the list lifts the ignore, which also queues a refresh of the
/// room's state. Weaker oracle: the `/sync` answers are scripted as a spec-following server sends them.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct IgnoredUsersCompositionTests {
    /// The room, which Alice and the account's user are joined to.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of every `/sync` request, as the wire sees it.
    static let syncPath = "/_matrix/client/v3/sync"

    /// Alice's stored message leaves the shown timeline once sync delivers a list ignoring her, while the account's own
    /// message stays; a later list without her brings her message back and leaves a `sync.refreshRoomState` intent
    /// for the room they share.
    @Test func ignoringAliceHidesHerMessageInTheOpenTimelineAndUnignoringRefreshesTheRoom() async throws {
        // Arrange
        let own = SceneMessage.ownText("$own:fabric.test", in: Self.room, body: "mine", at: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, messages: 1, extra: [own]) { scene, _ in
            scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.response("s1", ignoring: [AppScene.alice]))
        }
        try await open.showRoomWithRows(Self.room)

        // Act
        await open.scene.settle { Self.messages(open) == ["$own:fabric.test"] }
        let ignored = Self.messages(open)
        let refreshesWhileIgnored = try await open.scene.intentKinds(of: open.account.key).filter { $0 == "sync.refreshRoomState" }
        open.scene.transport.answer(.get, Self.syncPath, status: 200, body: Self.response("s2", ignoring: []))
        await open.scene.settle { Self.messages(open).count == 2 }
        let restored = Self.messages(open)
        try await open.scene.waitForIntent("sync.refreshRoomState", of: open.account.key, feed: open.session.surface.feed)
        let refreshes = try await open.scene.intentKinds(of: open.account.key).filter { $0 == "sync.refreshRoomState" }
        await open.close()

        // Assert
        #expect(ignored == ["$own:fabric.test"])
        #expect(refreshesWhileIgnored.isEmpty)
        #expect(restored == ["$m0-0:fabric.test", "$own:fabric.test"])
        #expect(refreshes.count == 1)
    }

    /// A `/sync` answer with next batch `next` whose global account data is an `m.ignored_user_list` of `users`.
    static func response(_ next: String, ignoring users: [UserId]) -> String {
        let members = users.map { #""\#($0.rawValue)":{}"# }.joined(separator: ",")
        return #"{"next_batch":"\#(next)","account_data":{"events":[{"type":"m.ignored_user_list","content":{"ignored_users":{\#(members)}}}]}}"#
    }

    /// The event IDs of the message rows the window's timeline shows, in order.
    static func messages(_ open: OpenWindow) -> [String] {
        open.window.timeline.displayed.compactMap { item -> String? in
            guard case .message(let message) = item.content else {
                return nil
            }
            return message.header.event.rawValue
        }
    }
}
