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
@Suite(.serialized, .scratchDirectory)
struct ReplyFetchCompositionTests {
    /// The room.
    static let room = try! RoomId("!room0:fabric.test")
    /// The path of the target's fetch, as the wire sees it.
    static let targetPath = "/_matrix/client/v3/rooms/!room0:fabric.test/event/$target:fabric.test"

    /// Alice replied to a message this store never received, and the app owns the account: showing the room fetches the
    /// message by ID exactly once and the reply's quote then shows its text, while the timeline still shows only the
    /// reply.
    @Test func replyToAnUnstoredMessageOfAnOwnedAccountFetchesItOnceAndTheQuoteResolves() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, extra: [Self.reply]) { scene, _ in
            scene.transport.answer(.get, Self.targetPath, status: 200, body: Self.target)
        }
        await open.waitUntilOwned()

        // Act
        try await open.showRoomWithRows(Self.room)
        await open.scene.settle { Self.resolved(Self.quote(in: open.window.timeline.displayed)) }
        let rest = await open.scene.rest()
        let quote = Self.quote(in: open.window.timeline.displayed)
        let messages = Self.messageRows(in: open.window.timeline.displayed)
        let fetches = open.scene.transport.count(.get, Self.targetPath)
        await open.close()

        // Assert
        #expect(rest == .resting)
        #expect(quote?.event == (try EventId("$target:fabric.test")))
        #expect(Self.quotedDocument(quote) == RichContent.document(plainBody: "lunch at noon?"))
        #expect(fetches == 1)
        #expect(messages == 1)
    }

    /// The room is shown while another process holds the account's lease: no fetch is sent and the quote waits as a
    /// placeholder; once the holder lets go and the app owns the account, the message is fetched exactly once and the
    /// quote resolves.
    @Test func replyShownBeforeTheAccountIsOwnedFetchesItsTargetOnceTheAppOwnsIt() async throws {
        // Arrange
        let bench = try await WindowBench.launch(rooms: 1, extra: [Self.reply]) { scene, _ in
            scene.transport.answer(.get, Self.targetPath, status: 200, body: Self.target)
        }
        try await bench.open.showRoomWithRows(Self.room)
        let restWhileHeld = await bench.scene.rest()
        let quoteWhileHeld = Self.quote(in: bench.window.timeline.displayed)
        let fetchesWhileHeld = bench.scene.transport.count(.get, Self.targetPath)

        // Act
        bench.releaseHolder()
        await bench.open.waitUntilOwned()
        await bench.scene.settle { Self.resolved(Self.quote(in: bench.window.timeline.displayed)) }
        let rest = await bench.scene.rest()
        let quote = Self.quote(in: bench.window.timeline.displayed)
        let fetches = bench.scene.transport.count(.get, Self.targetPath)
        await bench.close()

        // Assert
        #expect(restWhileHeld == .resting)
        #expect(quoteWhileHeld?.event == (try EventId("$target:fabric.test")))
        #expect(Self.resolved(quoteWhileHeld) == false)
        #expect(fetchesWhileHeld == 0)
        #expect(rest == .resting)
        #expect(Self.quotedDocument(quote) == RichContent.document(plainBody: "lunch at noon?"))
        #expect(fetches == 1)
    }

    /// Alice's reply to `$target`, which the store never received.
    static let reply = SceneMessage(
        room: room, id: "$reply:fabric.test", type: "m.room.message",
        content: #"{"msgtype":"m.text","body":"sure","m.relates_to":{"m.in_reply_to":{"event_id":"$target:fabric.test"}}}"#,
        timestamp: 1_700_000_200_000)

    /// The server's answer for the target.
    static let target =
        #"{"event_id":"$target:fabric.test","room_id":"!room0:fabric.test","type":"m.room.message","sender":"@alice:fabric.test","origin_server_ts":1700000100000,"content":{"msgtype":"m.text","body":"lunch at noon?"}}"#

    /// Whether `quote` shows its target.
    static func resolved(_ quote: ReplyQuote?) -> Bool {
        if case .shown? = quote?.target { true } else { false }
    }

    /// The document the quote shows of its target message, or `nil` while it shows none.
    static func quotedDocument(_ quote: ReplyQuote?) -> RichDocument? {
        guard case .shown(.message(let message))? = quote?.target else {
            return nil
        }
        return message.document
    }

    /// The number of message rows among `items`.
    static func messageRows(in items: [TimelineItem]) -> Int {
        items.filter { if case .message = $0.content { true } else { false } }.count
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
