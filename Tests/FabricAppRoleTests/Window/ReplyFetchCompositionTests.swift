import AppKit
import FabricAPI
import FabricAppRole
import FabricCore
import FabricPresentation
import FabricRichText
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// Fetch by ID composed into the production window (DC 8.6, 8.8): a reply whose target the store lacks quotes a
/// placeholder, the shown account's lease fetches the target with `GET /rooms/{roomId}/event/{eventId}` through the
/// app's `LeaseEventLoading` and the runtime's `EventLoader`, and the quote resolves from the stored answer.
@MainActor
@Suite(.serialized, .scratchDirectory, .timeLimit(.minutes(2)))
struct ReplyFetchCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of the target's fetch, as the wire sees it.
    static let targetPath = "/_matrix/client/v3/rooms/!room0:fabric.test/event/$target:fabric.test"

    /// Alice replied to a message this store never received: showing the room fetches the message once by ID and the
    /// reply's quote then shows its text, while the timeline still shows only the reply.
    @Test func replyToUnstoredMessageFetchesItByIdAndTheQuoteResolves() async throws {
        // Arrange
        let reply = SceneMessage(
            room: Self.room, id: "$reply:fabric.test", type: "m.room.message",
            content: #"{"msgtype":"m.text","body":"sure","m.relates_to":{"m.in_reply_to":{"event_id":"$target:fabric.test"}}}"#,
            timestamp: 1_700_000_200_000)
        let open = try await OpenWindow.launch(rooms: 1, extra: [reply]) { scene, _ in
            scene.transport.answer(
                .get, Self.targetPath, status: 200,
                body: #"{"event_id":"$target:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"lunch at noon?"}}"#)
        }

        // Act
        try await open.showRoomWithRows(Self.room)
        await open.scene.settle { if case .shown = Self.quote(in: open.window.timeline.displayed)?.target { true } else { false } }
        let quote = Self.quote(in: open.window.timeline.displayed)
        let messages = open.window.timeline.displayed.filter { if case .message = $0.content { true } else { false } }.count
        let fetches = open.scene.transport.paths.filter { $0 == Self.targetPath }.count
        await open.close()

        // Assert
        #expect(quote?.event == (try EventId("$target:fabric.test")))
        if case .shown(.message(let message))? = quote?.target {
            #expect(message.document == RichContent.document(plainBody: "lunch at noon?"))
        } else {
            Issue.record("the quote did not resolve: \(String(describing: quote))")
        }
        #expect(fetches == 1)
        #expect(messages == 1)
    }

    /// The quote of the first reply row among `items`.
    static func quote(in items: [TimelineItem]) -> ReplyQuote? {
        for item in items {
            if case .message(let message) = item.content, case .to(let quote) = message.reply {
                return quote
            }
        }
        return nil
    }
}
