import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Testing

/// A reply typed into a notification that the background part kept in the account's inbox (`NotificationReplyCommand`,
/// K3): the account's process imports it as one ordinary send carrying the typed text, so the person sees it in the
/// conversation as any message, held with Send Now and Delete when it cannot go. It is sent once whatever imports it
/// how often, and a build that does not know the kind keeps it in the inbox untouched until one that does reads it.
@Suite(.scratchDirectory)
struct NotificationReplyImportTests {
    /// The kept reply becomes one send in its conversation whose body is the text typed, with its transaction.
    @Test func aKeptReplyBecomesOneSendWithTheTextTyped() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let reply = NotificationReplyCommand(
            room: try await Self.nid(of: SendHarness.room, in: harness), event: nil, threadRoot: nil, text: UserText("on my way"), transaction: .generate())

        // Act
        _ = try await harness.submit(reply, lane: .independent)
        let content = try await harness.content(reply.transaction)
        let sends = try await harness.intents().filter { $0.contains("sync.sendRoomEvent") }

        // Assert
        #expect(content?["body"] == "on my way")
        #expect(content?["msgtype"] == "m.text")
        #expect(sends.count == 1)
    }

    /// The same kept reply imported again, by another process coming up at the same time or after a crash between the
    /// import and the inbox's trim, records nothing more: one send.
    @Test func aKeptReplyIsSentOnceHoweverOftenItIsImported() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let reply = NotificationReplyCommand(
            room: try await Self.nid(of: SendHarness.room, in: harness), event: nil, threadRoot: nil, text: UserText("on my way"), transaction: .generate())
        let command = try Command(reply, lane: .independent, origin: .ui)
        let second = CommandImporter(inbox: harness.inbox, writer: harness.writer, handlers: try Self.handlers(of: harness), time: ManualTimeSource().timeSource)

        // Act
        _ = try await harness.submitter.submit(command)
        async let first = harness.importer.importPending()
        async let other = second.importPending()
        _ = try await (first, other)
        _ = try await harness.submitter.submit(command)
        _ = try await harness.importer.importPending()
        let sends = try await harness.intents().filter { $0.contains("sync.sendRoomEvent") }

        // Assert
        #expect(sends.count == 1)
    }

    /// A build that does not know the kind leaves the reply in the inbox, imports nothing of it and loses nothing; the
    /// build that knows it then sends the text.
    @Test func anOlderBuildHoldsAKeptReplyAndLosesNothing() async throws {
        // Arrange
        let harness = try await SendHarness.make()
        let reply = NotificationReplyCommand(
            room: try await Self.nid(of: SendHarness.room, in: harness), event: nil, threadRoot: nil, text: UserText("on my way"), transaction: .generate())
        let command = try Command(reply, lane: .independent, origin: .ui)
        let older = CommandImporter(inbox: harness.inbox, writer: harness.writer, handlers: CommandHandlerRegistry(), time: ManualTimeSource().timeSource)

        // Act
        _ = try await harness.submitter.submit(command)
        let olderReport = try await older.importPending()
        let afterOlder = try await harness.content(reply.transaction)
        _ = try await harness.importer.importPending()
        let afterNewer = try await harness.content(reply.transaction)

        // Assert
        #expect(olderReport.waiting == [command.id])
        #expect(olderReport.imported.isEmpty)
        #expect(afterOlder == nil)
        #expect(afterNewer?["body"] == "on my way")
    }

    /// The store number of `room`.
    static func nid(of room: RoomId, in harness: SendHarness) async throws -> RoomNid {
        let lookup = try await harness.read { snapshot throws(StoreFailure) in try snapshot.lookup(room) }
        guard case .interned(let nid) = lookup else {
            throw NotificationReplyImportError.roomNotInterned
        }
        return nid
    }

    /// The command handlers of the harness's build.
    static func handlers(of harness: SendHarness) throws -> CommandHandlerRegistry {
        var handlers = CommandHandlerRegistry()
        try SendPipeline(context: harness.context, profile: .member).register(into: &handlers, kinds: harness.kinds)
        return handlers
    }
}

/// Why the reply test could not start.
private enum NotificationReplyImportError: Error {
    /// The harness's room has no store number.
    case roomNotInterned
}
