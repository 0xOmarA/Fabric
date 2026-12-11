import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestTime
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

    /// A fully-read command behind the marker another device set, as sync stored it, publishes nothing after a
    /// relaunch (no outbox row): the server's marker must never move back (U10, PN 1.11.3).
    @Test func fullyReadBehindTheSyncedMarkerIsNotPublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, Self.tenMessages, edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.fully_read", content: #"{"event_id":"$m10"}"#)

        // Act
        try await harness.submitAndImport(SetFullyReadCommand(room: Self.room, event: try EventId("$m5")))
        let intents = try await harness.markerIntents()
        let stored = try await harness.fullyReadEvents(Self.room)

        // Assert
        #expect(intents.isEmpty)
        #expect(stored == ["$m10"])
        #expect(harness.server.received.isEmpty)
    }

    /// A stored marker naming an event the store has not placed cannot be ordered against the target, and the marker
    /// moves only contiguously from the current one (PN 1.11.3), so the command publishes nothing.
    @Test func fullyReadAtAnUnplacedSyncedMarkerIsNotPublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, Self.tenMessages, edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.fully_read", content: #"{"event_id":"$elsewhere"}"#)

        // Act
        try await harness.submitAndImport(SetFullyReadCommand(room: Self.room, event: try EventId("$m5")))
        let intents = try await harness.markerIntents()
        let stored = try await harness.fullyReadEvents(Self.room)

        // Assert
        #expect(intents.isEmpty)
        #expect(stored == ["$elsewhere"])
    }

    /// The forward control: a target after the synced marker is echoed and published at that event.
    @Test func fullyReadAheadOfTheSyncedMarkerIsPublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, Self.tenMessages, edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.fully_read", content: #"{"event_id":"$m5"}"#)
        let intent = try await harness.submitImportingIntent(SetFullyReadCommand(room: Self.room, event: try EventId("$m10")))

        // Act
        let outcome = try await harness.run(intent)
        let stored = try await harness.fullyReadEvents(Self.room)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(stored == ["$m10"])
        #expect(harness.server.received == [ReceivedMarkerRequest(path: Self.readMarkersPath, body: #"{"m.fully_read":"$m10"}"#)])
    }

    /// The fully-read marker goes to `/read_markers` under `m.fully_read` and nothing else: no `m.read` or
    /// `m.read.private` key rides along (read_markers.yaml).
    @Test func fullyReadIsPublishedUnderMFullyReadOnly() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2")], edges: try UnreadEdges.first())
        let intent = try await harness.submitImportingIntent(SetFullyReadCommand(room: Self.room, event: try EventId("$m1")))

        // Act
        let outcome = try await harness.run(intent)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.received == [ReceivedMarkerRequest(path: Self.readMarkersPath, body: #"{"m.fully_read":"$m1"}"#)])
    }

    /// A receipt command behind the account's own receipt that sync stored from another device publishes nothing,
    /// though the outbox holds no row (PN 1.11.3 Durability: never behind the effective position).
    @Test func receiptBehindTheSyncedOwnReceiptIsNotPublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, Self.tenMessages, edges: try UnreadEdges.first())
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m10"))

        // Act
        try await harness.submitAndImport(Self.markRead("$m5"))
        let intents = try await harness.markerIntents()
        let stored = try await harness.fixture.receiptRow(Self.room, user: UnreadFixture.me)

        // Assert
        #expect(intents.isEmpty)
        #expect(stored.map(\.event) == ["$m10"])
    }

    /// Mark as Read skips the user's own newest message: the spec says clients should not send read receipts for
    /// their own events, so the receipt and the read marker name the newest event another user sent, each sent once.
    @Test func markRoomReadSkipsTheUsersOwnNewestEvent() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room, [.message("$m1"), .message("$m2", from: UnreadFixture.me)], edges: try UnreadEdges.first())
        let intent = try await harness.submitImportingIntent(
            MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        let outcome = try await harness.run(intent)

        let stored = try await harness.fullyReadEvents(Self.room)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(Self.byPath(harness.server.received) == [Self.fullyRead("$m1"), Self.receipt("m.read", "$m1")])
        #expect(stored == ["$m1"])
    }

    @Test func openingReadStopsAtTheSnapshotThatWasClicked() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        let clicked = try await harness.fixture.readers.read { _ in true }.version.commitSeq
        try await harness.fixture.sync(Self.room, [.message("$m2")], edges: try UnreadEdges.next(since: 1, limit: 20))

        // Act
        try await harness.submitAndImport(MarkRoomReadCommand(
            room: Self.room, receipt: .readPrivate, evidence: ReadEvidence(userAction: .openConversation), through: clicked))
        let marker = try await harness.fullyReadEvents(Self.room)
        let receipt = try await harness.fixture.receiptRow(Self.room, user: UnreadFixture.me, type: "m.read.private")

        // Assert
        #expect(marker == ["$m1"])
        #expect(receipt.map(\.event) == ["$m1"])
    }

    /// When every event after the own receipt is the user's own, Mark as Read sends no receipt but still resets the
    /// marked-unread flag, exactly as opening the room does (PN 1.11.3 Marked unread row).
    @Test func markRoomReadWithOnlyOwnEventsSendsNoReceiptButResetsMarkedUnread() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.sync(Self.room, [.message("$m2", from: UnreadFixture.me)], edges: try UnreadEdges.next(since: 1, limit: 20))
        let intent = try await harness.submitImportingIntent(
            MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        let outcome = try await harness.run(intent)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(!harness.server.received.contains { $0.path.contains("/receipt/") })
        #expect(harness.server.accountDataWrites == [Self.markedUnread(false)])
    }

    /// The receipt's `thread_id` on the wire follows its scope (receipts.yaml, PN 1.11.3 Threads row): absent for an
    /// unthreaded receipt, `main` for the main timeline, the root's ID in a thread; the path names the event and
    /// `m.read`.
    @Test(arguments: WireThreadCase.allCases)
    func receiptThreadIdOnTheWire(_ wire: WireThreadCase) async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room, [.message("$root"), .threadReply("$reply", root: try EventId("$root"))], edges: try UnreadEdges.first())
        let intent = try await harness.submitImportingIntent(
            MarkReadCommand(
                room: Self.room, event: try EventId("$reply"), thread: try wire.thread(), receipt: .read,
                evidence: ReadEvidence(userAction: .notificationAction)))

        // Act
        let outcome = try await harness.run(intent)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.received == [
            ReceivedMarkerRequest(path: "/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$reply", body: wire.body)
        ])
    }

    /// Two mark-read commands imported before the intent runs coalesce: the one intent publishes the newer receipt
    /// once (DC 5.6, 11.5).
    @Test func newerReceiptImportedBeforeSendingIsTheOnePublished() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.first())
        let intent = try await harness.submitImportingIntent(Self.markRead("$m2"))
        _ = try await harness.submitImportingIntent(Self.markRead("$m3"))

        // Act
        let outcome = try await harness.run(intent)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.received.map(\.path) == ["/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m3"])
    }

    /// A receipt the server's rate limit refuses waits the thirty seconds it was told while the user reads further: once
    /// the wait is over the intent publishes the newest receipt only, never the refused older one again, so a limited
    /// server gets one request, not two.
    @Test func rateLimitedReceiptPublishesTheNewestAfterTheWaitNotTheRefusedOne() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.first())
        harness.server.rateLimitNext(retryAfter: .seconds(30))
        try await harness.submitAndImport(Self.markRead("$m2"))
        let engine = try await harness.startEngine()
        let sentBeforeTheWait = harness.server.received.map(\.path)

        // Act
        try await harness.submitAndImport(Self.markRead("$m3"))
        await harness.time.settle()
        await harness.time.advance(by: .seconds(30))
        await harness.time.settle()
        let left = try await harness.markerIntents()
        await engine.stop()

        // Assert
        #expect(sentBeforeTheWait == ["/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m2"])
        #expect(
            harness.server.received.map(\.path) == [
                "/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m2", "/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m3",
            ])
        #expect(left.allSatisfy { $0 != .pending })
    }

    /// A mark-read command for an older event than the one already desired never moves the outbox back: the newer
    /// receipt is published and the counts stay at the newer position.
    @Test func olderReceiptAfterANewerOneKeepsTheNewer() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2"), .message("$m3")], edges: try UnreadEdges.first())
        let intent = try await harness.submitImportingIntent(Self.markRead("$m3"))
        _ = try await harness.submitImportingIntent(Self.markRead("$m1"))

        // Act
        let outcome = try await harness.run(intent)
        let counts = try await harness.fixture.mainCounts(Self.room)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.received.map(\.path) == ["/_matrix/client/v3/rooms/!markers:example.org/receipt/m.read/$m3"])
        #expect(counts.unread == .exact(0))
    }

    /// Marking a room read sends one unthreaded receipt of the chosen type at the newest placed event another user
    /// sent, whatever its type (a reaction here), and the read marker at the same event; the room's counts drop to zero
    /// (U4). With private receipts chosen, nothing public goes out: the receipt is `m.read.private` and `/read_markers`
    /// carries `m.fully_read` alone, no `m.read`.
    @Test func markRoomReadTargetsTheNewestOtherUsersEventOfAnyType() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room, [.message("$m1"), .reaction("$r1", to: try EventId("$m1"))], edges: try UnreadEdges.first())
        let intent = try await harness.submitImportingIntent(
            MarkRoomReadCommand(room: Self.room, receipt: .readPrivate, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        let outcome = try await harness.run(intent)
        let counts = try await harness.fixture.mainCounts(Self.room)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(Self.byPath(harness.server.received) == [Self.fullyRead("$r1"), Self.receipt("m.read.private", "$r1")])
        #expect(counts.unread == .exact(0))
    }

    /// The fully-read marker and the marked-unread flag are each echoed at import and each published by one request
    /// once the engine has nothing left to do: `/read_markers` for the marker and room account data for the flag, in
    /// either order, and no marker intent stays behind.
    @Test func fullyReadAndMarkedUnreadEchoLocallyAndEachSendOneRequest() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetFullyReadCommand(room: Self.room, event: try EventId("$m1")))
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        let echoed = try await harness.fixture.counts(Self.room)

        // Act
        try await harness.publish()
        let intents = try await harness.markerIntents()

        // Assert
        guard case .counted(let counts) = echoed else {
            Issue.record("the room has no counts: \(echoed)")
            return
        }
        #expect(counts.markedUnread == .yes)
        #expect(intents.isEmpty)
        #expect(harness.server.received.map(\.path).sorted() == [Self.readMarkersPath, Self.markedUnreadPath])
    }

    /// Opening a room whose flag was published resets it: the reset is echoed at import and written as room account
    /// data after the flag, so the server receives the same document twice, `unread: true` then `unread: false`.
    @Test func resetOfAPublishedMarkedRoomIsEchoedAndWrittenAfterTheFlag() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.publish()
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let echoed = try await harness.fixture.counts(Self.room)

        // Act
        try await harness.publish()
        let intents = try await harness.markerIntents()

        // Assert
        guard case .counted(let counts) = echoed else {
            Issue.record("the room has no counts: \(echoed)")
            return
        }
        #expect(counts.markedUnread == .no)
        #expect(intents.isEmpty)
        #expect(harness.server.received.map(\.path) == [Self.markedUnreadPath, Self.markedUnreadPath])
        #expect(harness.server.accountDataWrites == [Self.markedUnread(true), Self.markedUnread(false)])
    }

    /// Marking a marked room read clears the flag with the receipt's echo and publishes the receipt, the read marker
    /// and the reset, each once (spec: a client marking a room read with a receipt resets the flag simultaneously).
    @Test func markRoomReadOfAMarkedRoomSendsTheReceiptAndTheReset() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.publish()
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        try await harness.publish()
        let counts = try await harness.fixture.counts(Self.room)
        let intents = try await harness.markerIntents()

        // Assert
        guard case .counted(let cleared) = counts else {
            Issue.record("the room has no counts: \(counts)")
            return
        }
        #expect(cleared.markedUnread == .no)
        #expect(intents.isEmpty)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(true), Self.markedUnread(false)])
        #expect(
            Self.byPath(harness.server.received.filter { $0.path != Self.markedUnreadPath }) == [
                Self.fullyRead("$m1"), Self.receipt("m.read", "$m1"),
            ])
        #expect(harness.server.received.filter { $0.path == Self.markedUnreadPath }.count == 2)
    }

    /// An own unthreaded receipt from another client clears the flag only locally (DC 11.3) while the server may still
    /// say the room is marked unread, so opening the room afterwards writes the reset, once.
    @Test func resetAfterAnOwnReceiptFromAnotherClientClearedTheFlagIsWritten() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        let cleared = try await harness.fixture.counts(Self.room)
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))

        // Act
        try await harness.publish()
        let intents = try await harness.markerIntents()

        // Assert
        guard case .counted(let counts) = cleared else {
            Issue.record("the room has no counts: \(cleared)")
            return
        }
        #expect(counts.markedUnread == .no)
        #expect(intents.isEmpty)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(false)])
    }

    /// Once the reset that followed a received own receipt's local clear was written, opening the room again before
    /// the server's document arrives queues nothing: the command's echo made the local value the account's, so the
    /// room no longer stands as cleared only locally (DC 11.5).
    @Test func secondOpeningAfterTheWrittenResetOfAReceivedClearQueuesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.marked_unread", content: #"{"unread":true}"#)
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m1"))
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        try await harness.publish()

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(intents.isEmpty)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(false)])
    }

    /// Opening a marked room right after marking it read, before the reset the mark-read queued is sent, joins that
    /// live reset: three intents (the receipt, the read marker and the reset) before and after the opening, and
    /// `unread: false` and the read marker are each written once.
    @Test func openingBeforeTheMarkReadResetIsSentJoinsItsLiveIntent() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.publish()
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))
        let afterMarkRead = try await harness.markerIntents()

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let afterOpening = try await harness.markerIntents()
        try await harness.publish()
        let afterPublishing = try await harness.markerIntents()

        // Assert
        #expect(afterMarkRead == [.pending, .pending, .pending])
        #expect(afterOpening == [.pending, .pending, .pending])
        #expect(afterPublishing.isEmpty)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(true), Self.markedUnread(false)])
        #expect(harness.server.received.filter { $0.path == Self.readMarkersPath } == [Self.fullyRead("$m1")])
    }

    /// Mark as Read where the stored read marker is already at the newest event another user sent, or after it (at the
    /// user's own newer message), sends the receipt alone: no `/read_markers` request, and the marker stays where it is.
    @Test(arguments: ["$m2", "$m3"])
    func markRoomReadWithTheMarkerAtOrAfterTheNewestSendsNoReadMarker(_ marker: String) async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(
            Self.room, [.message("$m1"), .message("$m2"), .message("$m3", from: UnreadFixture.me)], edges: try UnreadEdges.first())
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.fully_read", content: #"{"event_id":"\#(marker)"}"#)
        let intent = try await harness.submitImportingIntent(
            MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        let outcome = try await harness.run(intent)
        let stored = try await harness.fullyReadEvents(Self.room)

        // Assert
        #expect(outcome == .succeeded || outcome == .removed)
        #expect(harness.server.received == [Self.receipt("m.read", "$m2")])
        #expect(stored == [marker])
    }

    /// Mark as Read where the own receipt is already at the newest event another user sent but the read marker is
    /// behind it sends the read marker alone, once, at that event: no receipt request.
    @Test func markRoomReadWithTheReceiptThereSendsOnlyTheReadMarker() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1"), .message("$m2")], edges: try UnreadEdges.first())
        try await harness.fixture.receipt(Self.room, from: UnreadFixture.me, at: try EventId("$m2"))
        try await harness.fixture.setRoomAccountData(Self.room, type: "m.fully_read", content: #"{"event_id":"$m1"}"#)
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))

        // Act
        try await harness.publish()
        let stored = try await harness.fullyReadEvents(Self.room)
        let intents = try await harness.markerIntents()

        // Assert
        #expect(harness.server.received == [Self.fullyRead("$m2")])
        #expect(stored == ["$m2"])
        #expect(intents.isEmpty)
    }

    /// Once the reset a mark-read queued was written, opening the room before the server's echo arrives queues
    /// nothing: the written value is the account's.
    @Test func openingAfterTheMarkReadResetWasWrittenQueuesNothing() async throws {
        // Arrange
        let harness = try await MarkerHarness.make(room: Self.room)
        try await harness.fixture.sync(Self.room, [.message("$m1")], edges: try UnreadEdges.first())
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .yes))
        try await harness.publish()
        try await harness.submitAndImport(MarkRoomReadCommand(room: Self.room, receipt: .read, evidence: ReadEvidence(userAction: .markRoomRead)))
        try await harness.publish()
        let published = try await harness.markerIntents()

        // Act
        try await harness.submitAndImport(SetMarkedUnreadCommand(room: Self.room, flag: .no))
        let intents = try await harness.markerIntents()

        // Assert
        #expect(published.isEmpty)
        #expect(intents.isEmpty)
        #expect(harness.server.accountDataWrites == [Self.markedUnread(true), Self.markedUnread(false)])
    }

    /// Ten messages from another user, `$m1` to `$m10`.
    static let tenMessages: [UnreadEvent] = (1...10).map { UnreadEvent.message("$m\($0)") }

    /// `requests` ordered by path, so two requests of different paths that two intents send in either order compare
    /// exactly.
    static func byPath(_ requests: [ReceivedMarkerRequest]) -> [ReceivedMarkerRequest] {
        requests.sorted { $0.path < $1.path }
    }

    /// The `/read_markers` request that moves the read marker to `event`, with `m.fully_read` alone in its body.
    static func fullyRead(_ event: String) -> ReceivedMarkerRequest {
        ReceivedMarkerRequest(path: readMarkersPath, body: #"{"m.fully_read":"\#(event)"}"#)
    }

    /// The unthreaded receipt request of `type` (`m.read` or `m.read.private`) at `event`, with an empty body.
    static func receipt(_ type: String, _ event: String) -> ReceivedMarkerRequest {
        ReceivedMarkerRequest(path: "/_matrix/client/v3/rooms/!markers:example.org/receipt/\(type)/\(event)", body: "{}")
    }

    /// The decoded `/read_markers` path of the room.
    static let readMarkersPath = "/_matrix/client/v3/rooms/!markers:example.org/read_markers"

    /// The decoded path of the room's `m.marked_unread` account data.
    static let markedUnreadPath = "/_matrix/client/v3/user/@me:example.org/rooms/!markers:example.org/account_data/m.marked_unread"

    /// The body of an `m.marked_unread` write.
    static func markedUnread(_ unread: Bool) -> JSONObject {
        JSONObject(members: [JSONObject.Member(key: "unread", value: .bool(unread))])
    }

    /// A mark-read command at an event of the room's timeline.
    static func markRead(_ event: String) -> MarkReadCommand {
        MarkReadCommand(room: room, event: try! EventId(event), thread: .unthreaded, receipt: .read, evidence: ReadEvidence(userAction: .notificationAction))
    }
}

/// The receipt scopes whose `thread_id` the wire test checks, with the body each must send.
enum WireThreadCase: String, CaseIterable, Sendable, CustomTestStringConvertible {
    /// No thread: no `thread_id` key.
    case unthreaded
    /// The main timeline: `thread_id` is `main`.
    case main
    /// A thread: `thread_id` is the root.
    case thread

    /// The command's thread.
    func thread() throws -> MarkerThread {
        switch self {
        case .unthreaded: .unthreaded
        case .main: .main
        case .thread: .thread(root: try EventId("$root"))
        }
    }

    /// The exact body the receipt request must carry.
    var body: String {
        switch self {
        case .unthreaded: "{}"
        case .main: #"{"thread_id":"main"}"#
        case .thread: #"{"thread_id":"$root"}"#
        }
    }

    /// The case's name in test output.
    var testDescription: String { rawValue }
}
