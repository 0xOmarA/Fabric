import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Foundation
import Testing

/// The own-marker commands from import to the server (DC 11.5): the local echo, the coalescing outbox and
/// the requests `sync.publishMarker` sends.
@Suite(.scratchDirectory)
struct MarkerCommandTests {
    /// The room every test uses.
    static let room = try! RoomId("!markers:example.org")

    /// The receipt's local echo is applied in the import transaction: the counts drop before any request is
    /// sent, and one pending intent waits to publish it.
    @Test func markReadEchoDropsCountsInTheImportTransaction() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.first())

        // Act
        try await harness.submitAndImport(Self.markRead("$m2"))
        let counts = try await harness.fixture.mainCounts(Self.room)
        let intents = try await harness.markerIntents()

        // Assert
        #expect(counts.unread == .exact(1))
        #expect(intents == [.pending])
        #expect(harness.server.requests.isEmpty)
    }

    /// Two mark-read commands imported before the intent runs coalesce into one intent that publishes the
    /// newer receipt once (DC 5.6, 11.5).
    @Test func receiptsImportedBeforeSendingPublishOnlyTheNewest() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(Self.markRead("$m2"))
        try await harness.submitAndImport(Self.markRead("$m3"))

        // Act
        try await harness.runEngine(until: "the receipt was published") { try await harness.markerIntents().isEmpty }

        // Assert
        #expect(harness.server.requests.map { $0.removingPercentEncoding } == ["/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m3"])
    }

    /// A mark-read command for an older event than the one already desired never moves the outbox back: the
    /// newer receipt is the one published and the counts stay at the newer position.
    @Test func olderReceiptCommandNeverMovesTheOutboxBack() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(Self.markRead("$m3"))
        try await harness.submitAndImport(Self.markRead("$m1"))

        // Act
        try await harness.runEngine(until: "the receipt was published") { try await harness.markerIntents().isEmpty }
        let counts = try await harness.fixture.mainCounts(Self.room)

        // Assert
        #expect(harness.server.requests.map { $0.removingPercentEncoding } == ["/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m3"])
        #expect(counts.unread == .exact(0))
    }

    /// Marking a room read sends one unthreaded receipt at the newest placed event of any type (U4).
    @Test func markRoomReadPublishesAtTheNewestEventOfAnyType() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room, [.message("$m1"), .reaction("$r1", to: try EventId("$m1"))], edges: try UnreadEdges.first())
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .readPrivate, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        try await harness.runEngine(until: "the receipt was published") { try await harness.markerIntents().isEmpty }

        // Assert
        #expect(harness.server.requests.map { $0.removingPercentEncoding } == ["/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read.private/$r1"])
        #expect(try await harness.fixture.mainCounts(Self.room).unread == .exact(0))
    }

    /// The fully-read marker is published through `/read_markers` and the marked-unread flag as room account
    /// data, each applied locally first.
    @Test func fullyReadAndMarkedUnreadArePublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetFullyReadCommand(room: Self.room, event: try EventId("$m1")))
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        guard case .counted(let echoed) = try await harness.fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await harness.runEngine(until: "both markers were published") { try await harness.markerIntents().isEmpty }

        // Assert
        #expect(echoed.markedUnread == .yes)
        #expect(Set(harness.server.requests.map { $0.removingPercentEncoding }) == [
            "/_matrix/client/v3/rooms/!markers:example.org/read_markers",
            "/_matrix/client/v3/user/@me:example.org/rooms/!markers:example.org/account_data/m.marked_unread",
        ])
    }

    /// The reset the app submits whenever the user opens a room (PN 1.11.3) changes nothing for a room that is not
    /// marked unread: no account-data write, no intent and no request.
    @Test func markedUnreadResetOfAnUnmarkedRoomPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// Opening a room marked unread resets the flag: the reset is applied locally at import and published as room
    /// account data.
    @Test func markedUnreadResetOfAMarkedRoomIsPublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.runEngine(until: "the flag was published") { try await harness.markerIntents().isEmpty }
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        guard case .counted(let echoed) = try await harness.fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Act
        try await harness.runEngine(until: "the reset was published") { try await harness.markerIntents().isEmpty }

        // Assert
        #expect(echoed.markedUnread == .no)
        #expect(harness.server.requests.map { $0.removingPercentEncoding } == [
            "/_matrix/client/v3/user/@me:example.org/rooms/!markers:example.org/account_data/m.marked_unread",
            "/_matrix/client/v3/user/@me:example.org/rooms/!markers:example.org/account_data/m.marked_unread",
        ])
    }

    /// Marking a room read resets its marked-unread flag on the server too (spec: a client that marks a room read
    /// with a receipt resets the flag simultaneously): the unthreaded receipt's echo clears the flag locally and
    /// the reset is published with the receipt.
    @Test func markRoomReadOfAMarkedRoomPublishesTheReset() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.runEngine(until: "the flag was published") { try await harness.markerIntents().isEmpty }
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        try await harness.runEngine(until: "the receipt and the reset were published") { try await harness.markerIntents().isEmpty }
        guard case .counted(let counts) = try await harness.fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }

        // Assert
        #expect(counts.markedUnread == .no)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(true), Self.markedUnread(false)])
        #expect(harness.server.requests.map { $0.removingPercentEncoding }.contains("/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m1"))
    }

    /// An own unthreaded receipt from another client clears the flag only locally (DC 11.3) while the server may
    /// still say the room is marked unread, so opening the room afterwards still publishes the reset (PN 1.11.3).
    @Test func resetAfterAReceivedOwnReceiptClearedTheFlagIsPublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        guard case .counted(let cleared) = try await harness.fixture.counts(Self.room) else {
            throw UnreadFixtureError.notCounted
        }
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))

        // Act
        try await harness.runEngine(until: "the reset was published") { try await harness.markerIntents().isEmpty }

        // Assert
        #expect(cleared.markedUnread == .no)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(false)])
    }

    /// Once the reset that followed a received own receipt's local clear was published, opening the room again before
    /// the server's document arrives publishes nothing more: the command's echo made the local value the account's, so
    /// the room no longer stands as cleared only locally (DC 11.5).
    @Test func openingAgainAfterTheResetOfAReceivedClearWasPublishedPublishesNothingMore() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        try await harness.runEngine(until: "the reset was published") { try await harness.markerIntents().isEmpty }

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(false)])
    }

    /// Once the server's own `unread: false` arrives after a local clear, the flag is the account's again and
    /// opening the room publishes nothing.
    @Test func resetAfterTheServerConfirmedTheClearPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":false}"#)

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// An own unthreaded receipt from another client that clears nothing, because the server's document already said
    /// `unread: false`, leaves the flag the account's: opening the room afterwards publishes nothing.
    @Test func resetAfterAReceivedOwnReceiptThatClearedNothingPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":false}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// A batch whose own unthreaded receipt clears a set flag and whose `m.marked_unread` document says `unread: false`
    /// is applied receipts first: the server's document, stored after the clear in the same transaction, makes the flag
    /// the account's, so opening the room afterwards publishes nothing.
    @Test func resetAfterABatchWhoseServerDocumentFollowsItsReceiptPublishesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receiptThenRoomAccountData(
            Self.room, from: UnreadFixture.me, at: try EventId("$m1"), type: "m.marked_unread", content: #"{"unread":false}"#)

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.requests.isEmpty)
    }

    /// Opening a marked room right after marking it read, before the server's echo of the reset, adds no second
    /// reset: the live reset intent the mark-read ensured publishes `unread: false` once.
    @Test func openingRightAfterMarkRoomReadOfAMarkedRoomAddsNoSecondReset() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.runEngine(until: "the flag was published") { try await harness.markerIntents().isEmpty }
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))
        let afterMarkRead = try await harness.markerIntents()

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let afterOpening = try await harness.markerIntents()
        try await harness.runEngine(until: "the receipt and the reset were published") { try await harness.markerIntents().isEmpty }

        // Assert
        #expect(afterMarkRead == [.pending, .pending])
        #expect(afterOpening == [.pending, .pending])
        #expect(harness.server.accountDataWrites == [Self.markedUnread(true), Self.markedUnread(false)])
    }

    /// Once the reset a mark-read ensured was published, opening the room before the server's echo arrives publishes
    /// nothing more: the published value is the account's.
    @Test func openingAfterMarkRoomReadPublishedTheResetPublishesNothingMore() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.runEngine(until: "the flag was published") { try await harness.markerIntents().isEmpty }
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))
        try await harness.runEngine(until: "the receipt and the reset were published") { try await harness.markerIntents().isEmpty }

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(true), Self.markedUnread(false)])
    }

    /// The body of an `m.marked_unread` write.
    static func markedUnread(_ unread: Bool) -> JSONObject {
        JSONObject(members: [JSONObject.Member(key: "unread", value: .bool(unread))])
    }

    /// A mark-read command at an event of the room's timeline.
    static func markRead(_ event: String) -> MarkReadCommand {
        MarkReadCommand(room: room, event: try! EventId(event), thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .notificationAction))
    }
}
