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
