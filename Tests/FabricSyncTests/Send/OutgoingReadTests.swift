import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The reads presentation and the ledger take of outgoing items (DC 12.3, 12.8; PN 1.7.3): the repository's merged
/// items and failures, and the notification responses that did not go out.
@Suite(.scratchDirectory)
struct OutgoingReadTests {
    /// Items render in one order: the store's rows by queue position, then inbox rows not yet imported; an item is
    /// shown once whichever source holds it.
    @Test func itemsMergeStoreRowsAndInboxRowsInDisplayOrder() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let imported = try SendHarness.text("imported")
        let waiting = try SendHarness.text("still in the inbox")
        try await harness.submit(imported)
        _ = try await SendSubmitter(submitter: harness.submitter, submissions: harness.submissions).submit(waiting, origin: .ui)

        // Act
        let items = try await harness.repository.items(in: SendHarness.room)

        // Assert
        #expect(items.map(\.transaction) == [imported.transaction, waiting.transaction])
        #expect(items.map(\.source) == [.store, .inbox])
        #expect(items.map(\.phase) == [.queued, .queued])
    }

    /// A refused item is the one entry of the "not sent" list, with its server reason; an item sent in another room
    /// afterwards is not in it. The refused send fails for good and the other succeeds, each with exactly one `PUT`.
    @Test func refusedItemIsTheOnlyFailedItemBesideASentOne() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let other = try RoomId("!other:example.org")
        try await harness.join(other)
        harness.server.refuse(1, with: .forbidden, status: 403)
        let refused = try SendHarness.text("refused")
        let sent = SendRoomEventCommand(room: other, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("fine"))
        let forbidden = try ErrorCode("M_FORBIDDEN")

        // Act
        let refusedOutcome = try await harness.settle(try await harness.submit(refused))
        let sentOutcome = try await harness.settle(try await harness.submit(sent))
        let failed = try await harness.repository.failedItems()

        // Assert
        #expect(refusedOutcome == .failed(.rejected(forbidden)))
        #expect(sentOutcome == .succeeded)
        #expect(failed.map(\.transaction) == [refused.transaction])
        #expect(failed.map(\.queue) == [.failed(.rejected(forbidden))])
        #expect(harness.server.puts.map(\.transaction) == [refused.transaction, sent.transaction])
    }

    /// A reply from a notification that the server refuses is the one notification response that did not go out, with
    /// its room and the server's reason; a refused send from the app's interface, in another room, is not one.
    @Test func notificationReplyTheServerRefusesIsTheOnlyUnsentResponse() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let other = try RoomId("!typed:example.org")
        try await harness.join(other)
        let notification = try NotificationIdentifier("fab1.m.test")
        harness.server.refuse(2, with: .forbidden, status: 403)
        let reply = try SendHarness.text("from the banner")
        let typed = SendRoomEventCommand(room: other, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("typed"))
        let replyIntent = try await harness.submit(reply, origin: .notificationResponse(notification))
        let typedIntent = try await harness.submit(typed)
        let forbidden = try ErrorCode("M_FORBIDDEN")

        // Act
        let outcomes = try await harness.settle([replyIntent, typedIntent])
        let unsent = try await harness.read { snapshot throws(StoreFailure) in try UnsentResponses.read(in: snapshot) }

        // Assert
        #expect(outcomes == [.failed(.rejected(forbidden)), .failed(.rejected(forbidden))])
        #expect(unsent.map(\.notification) == [notification])
        #expect(unsent.map(\.room) == [SendHarness.room])
        #expect(unsent.map(\.reason) == [.failed(.rejected(forbidden))])
        #expect(harness.server.puts.count == 2)
        #expect(Set(harness.server.puts.map(\.transaction)) == [reply.transaction, typed.transaction])
    }

    /// Sign Out's count of what has not reached the server (H-2), across rooms and sources: a refused message in one
    /// room and a sent one in another count one; a message still in the inbox and one only submitted in this process
    /// count too, each once although it is read from more than one source, and a message the server took is never
    /// counted.
    @Test func unsentCountCountsWhatHasNotReachedTheServerOnceAcrossRoomsAndSources() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let other = try RoomId("!other:example.org")
        try await harness.join(other)
        harness.server.refuse(1, with: .forbidden, status: 403)
        let refused = try SendHarness.text("refused")
        let sent = SendRoomEventCommand(room: other, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("fine"))
        _ = try await harness.settle(try await harness.submit(refused))
        _ = try await harness.settle(try await harness.submit(sent))
        let afterTheServer = try await harness.repository.unsentCount()
        let waiting = SendRoomEventCommand(
            room: other, transaction: .generate(), eventType: try EventType("m.room.message"), content: SendHarness.content("in the inbox"))

        // Act
        _ = try await SendSubmitter(submitter: harness.submitter, submissions: harness.submissions).submit(waiting, origin: .ui)
        let withTheInbox = try await harness.repository.unsentCount()

        // Assert
        #expect(afterTheServer == 1)
        #expect(withTheInbox == 2)
    }
}
