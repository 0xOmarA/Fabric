import FabricAPI
@testable import FabricAppRole
import FabricCore
import FabricPresentation
import FabricStore
import FabricStrings
import FabricSync
import FabricTestScratchTesting
import FabricUI
import FabricWork
import Testing

/// DESIGN 3.8.5, through the production composition: a removal the server refuses (`403 M_FORBIDDEN`, as after the power
/// levels changed) is said once, "This message couldn't be removed." with the refusal's reason under it, and the refusal
/// sync kept for that alert is dismissed; the message keeps its row. The same for the account's reaction taken back:
/// "This reaction couldn't be removed." ([C49]).
@MainActor
@Suite(.serialized, .scratchDirectory)
struct RefusedRemovalSaidTests {
    /// Alice's message in the first room.
    nonisolated static let message = try! EventId("$m0-0:fabric.test")

    /// Mistake: a refused removal says nothing, says the wrong act or reason, or leaves its refusal behind once said.
    @Test func aRemovalTheServerRefusesIsSaidOnceAndDismissed() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let room = open.rooms[0]
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        try await open.showRoomWithRows(room)
        open.scene.transport.answer(.put, pathPrefix: Self.redactions(of: room), status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        let readers = open.session.surface.readers
        let user = open.account.userId

        // Act
        await open.scene.settled { open.window.deleteEvent(Self.message, in: key) }
        await open.scene.settle { !open.scene.prompts.titledInformations.isEmpty }
        await open.scene.settle(untilAsync: {
            let left = try? await readers.read { snapshot throws(StoreFailure) -> Int in
                try OutgoingRedactions.refusals(in: room, account: user, in: snapshot).count
            }.value
            return left == 0
        })
        let said = open.scene.prompts.titledInformations
        let kept = open.window.timeline.displayed.contains { $0.id == .item(.event(Self.message)) }
        await open.close()

        // Assert
        #expect(said == [[L10n.timelineRemovalRefused(), RoomAdminCopy.failure(.connection(.refused(.forbidden)))]], "\(said)")
        #expect(kept)
    }

    /// Mistake: a reaction the server refuses to take back says nothing, or says it as a message's.
    @Test func aReactionTheServerRefusesToTakeBackIsSaidOnceAndDismissed() async throws {
        // Arrange
        let open = try await Self.launchWithOwnReaction()
        let room = open.rooms[0]
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        try await open.showRoomWithRows(room)
        open.scene.transport.answer(.put, pathPrefix: Self.redactions(of: room), status: 403, body: #"{"errcode":"M_FORBIDDEN","error":"no"}"#)
        let row = try #require(open.window.timeline.displayed.first { $0.id == .item(.event(Self.message)) })
        let readers = open.session.surface.readers
        let user = open.account.userId

        // Act
        await open.scene.settled { open.window.interact(.toggleReaction("👍"), on: row, in: key, anchor: nil) }
        await open.scene.settle { !open.scene.prompts.titledInformations.isEmpty }
        await open.scene.settle(untilAsync: {
            let left = try? await readers.read { snapshot throws(StoreFailure) -> Int in
                try OutgoingRedactions.refusals(in: room, account: user, in: snapshot).count
            }.value
            return left == 0
        })
        let said = open.scene.prompts.titledInformations
        await open.close()

        // Assert
        #expect(said == [[L10n.timelineReactionRemovalRefused(), RoomAdminCopy.failure(.connection(.refused(.forbidden)))]], "\(said)")
    }

    /// A window over one room holding Alice's message and the account's own synced 👍 on it.
    static func launchWithOwnReaction() async throws -> OpenWindow {
        let room = try RoomId("!room0:fabric.test")
        let annotation = SceneMessage(
            room: room, id: "$thumb-me:fabric.test", type: "m.reaction",
            content: #"{"m.relates_to":{"rel_type":"m.annotation","event_id":"\#(Self.message.rawValue)","key":"👍️"}}"#,
            timestamp: 1_700_000_200_000, sender: AppScene.me)
        let scene = try AppScene(syncJitter: .none)
        let account = try await scene.signIn()
        try await scene.join([SceneRoom(room: room, name: "Room 0", others: [], state: [])], in: account.key)
        try await scene.sync([SceneMessage.text(Self.message.rawValue, in: room, body: "message 0", at: 1_700_000_100_000), annotation], in: account.key)
        let composition = scene.composition()
        let run = scene.launch(composition)
        await scene.runUntilFirstFrame()
        await scene.milestones.waitFor("runtimeStarted")
        let open = OpenWindow(scene: scene, composition: composition, run: run, account: account, rooms: [room])
        await open.waitUntilOwned()
        return open
    }

    /// The prefix of `room`'s redaction requests.
    nonisolated static func redactions(of room: RoomId) -> String {
        "/_matrix/client/v3/rooms/\(room.rawValue)/redact/"
    }
}
