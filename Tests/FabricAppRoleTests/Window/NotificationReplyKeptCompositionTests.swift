import AppKit
import FabricAccount
import FabricAppRole
import FabricCore
import FabricNotify
import FabricRichText
import FabricRuntime
import FabricStore
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import Testing

/// A notification's Reply that could not be recorded, through the production composition (PN 1.8.7, K3): the UI role's
/// queue opens its conversation with the typed text after the conversation's draft in the message box, the box says the
/// reply was not sent, and the text is saved as the draft; a conversation the store cannot name brings the window
/// forward and says the reply with its text. No notification is posted and macOS is asked nothing: the router's hand
/// over is called as the router calls it.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct NotificationReplyKeptCompositionTests {
    /// Room 1 holds the draft "earlier draft"; the reply "see you at six" to its message comes back: Room 1 shows, its box
    /// holds the draft and then the reply, the notice says it was not sent, and after the 2 s save the file holds both.
    @Test func aReplyThatWasNotRecordedComesBackIntoItsConversation() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 2, messages: 1)
        let room = open.rooms[1]
        let key = TimelineKey(account: open.account.key, room: room, thread: .main)
        let file = try Self.file(of: open)
        try await file.save(Self.document(["earlier draft"]), for: key)
        let reply = UnsentReply(destination: try await Self.destination(of: try EventId("$m1-0:fabric.test"), in: room, open: open), text: UserText("see you at six"))
        let window = open.window

        // Act
        await open.scene.settled { await open.composition.queue.keep(reply) }
        await open.scene.settle { window.session?.shownRoom == room && window.pane.composer?.textView.string.contains("see you at six") == true }
        let shown = (window.session?.shownRoom, window.pane.composer?.textView.string, window.pane.composer?.notice)
        let shownDocument = try #require(window.pane.composer?.textView.document)
        await open.scene.time.advance(by: .seconds(2))
        _ = await open.scene.rest()
        let saved = try await file.draft(for: key)
        await open.close()

        // Assert
        #expect(shown.0 == room)
        #expect(shown.1 == "earlier draft\nsee you at six")
        #expect(shown.2 == .replyNotSent)
        #expect(shown.2?.text == "Your reply from a notification wasn't sent. It's here, ready to send.")
        #expect(saved == .saved(shownDocument))
    }

    /// A reply whose conversation the store cannot name brings the window forward and says the reply with its text.
    @Test func aReplyWhoseConversationCannotBeNamedIsSaidWithItsText() async throws {
        // Arrange
        let open = try await OpenWindow.launch(rooms: 1, messages: 1)
        let destination = NotificationDestination(account: open.account.key, target: .event(room: try RoomNid(9_999), event: try EventNid(9_999), threadRoot: nil))
        let reply = UnsentReply(destination: destination, text: UserText("see you at six"))

        // Act
        await open.scene.settled { await open.composition.queue.keep(reply) }
        let said = open.scene.prompts.informations
        await open.close()

        // Assert
        #expect(said == ["Your reply from a notification wasn't sent, and its conversation can't be opened right now. You wrote: “\u{2068}see you at six\u{2069}”"])
    }

    /// Paragraphs of `texts`.
    static func document(_ texts: [String]) -> RichDocument {
        RichDocument(blocks: texts.map { .paragraph([.text($0)]) })
    }

    /// The notification destination of `event` in `room`, with the store's nids, as the poster writes it.
    static func destination(of event: EventId, in room: RoomId, open: OpenWindow) async throws -> NotificationDestination {
        let target = try await open.scene.read(open.account.key) { snapshot throws(StoreFailure) -> DestinationTarget? in
            guard case .interned(let roomNid) = try snapshot.lookup(room), case .interned(let reference) = try snapshot.lookup(event) else {
                return nil
            }
            return .event(room: roomNid, event: reference.nid, threadRoot: nil)
        }
        return NotificationDestination(account: open.account.key, target: try #require(target))
    }

    /// The drafts file, read and written with the account's own key.
    static func file(of open: OpenWindow) throws -> DraftStore {
        let process = try #require(open.composition.process)
        let custodian = process.environment.custodian
        return DraftStore(database: process.uiState.database, keys: DraftSealingKeys { custodian.sealingKey(for: $0) })
    }
}
