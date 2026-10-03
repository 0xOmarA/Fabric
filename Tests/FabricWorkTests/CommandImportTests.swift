import FabricCore
import FabricStore
import FabricWork
import Testing

/// Command submission and import (backbone 4.2, 4.3; DC 5.6; attacks R1-IC-10, R2-INTEGRITY-11,
/// R2-NOTIFICATIONS-18).
struct CommandImportTests {
    /// The origin a producer puts into a command's sealed envelope reaches the intent unchanged through the
    /// inbox and the import transaction, for every origin (R2-NOTIFICATIONS-18).
    @Test(arguments: OriginCase.allCases)
    func commandOriginRoundTripsThroughInboxAndImport(_ originCase: OriginCase) async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let origin = try originCase.origin()
        let submitter = InboxCommandSubmitter(
            inbox: try await fixture.inbox(role: .agent), account: fixture.account, role: .agent,
            signals: SilentSignals(), localImports: ImportTrigger())
        let room = try TestRooms.r()
        let command = try Command(
            SendCommand(room: room, body: "reply", txnId: .generate()), lane: .serial(.room(room)), origin: origin)
        let owner = try await fixture.owner()
        let ownerInbox = try await fixture.inbox()
        let importer = CommandImporter(
            inbox: ownerInbox, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())))

        // Act
        let receipt = try await submitter.submit(command)
        let report = try await importer.importPending()
        let source = try await owner.source(IntentID(command.id))

        // Assert
        #expect(receipt == CommandReceipt(id: command.id, placement: .appended(InboxSequence(value: 1))))
        #expect(report.imported == [command.id])
        #expect(source == .found(.command(origin)))
        #expect(try await readableRows(ownerInbox).isEmpty)
    }

    /// An older owner leaves a command of an unknown kind in the inbox with no tombstone and holds its lane:
    /// the known send behind it in room R waits in order, the send in room S is imported. A newer owner then
    /// imports both R rows in their order (BB-A30 unit variant; the two-build system variant runs in W10.3).
    @Test func unknownCommandKindStaysInInboxInOrder() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: SilentSignals(), localImports: ImportTrigger())
        let future = try Command(FutureCommand(room: roomR, body: "future"), lane: .serial(.room(roomR)), origin: .ui)
        let sendR = try Command(
            SendCommand(room: roomR, body: "after future", txnId: .generate()), lane: .serial(.room(roomR)), origin: .ui)
        let sendS = try Command(
            SendCommand(room: roomS, body: "other room", txnId: .generate()), lane: .serial(.room(roomS)), origin: .ui)
        for command in [future, sendR, sendS] {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        let older = CommandImporter(inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: kinds))
        var newerHandlers = try TestRegistry.handlers(kinds: kinds)
        try newerHandlers.register(FutureHandler(creator: IntentCreator(kinds: kinds)))
        let newer = CommandImporter(inbox: inbox, writer: owner.writer, handlers: newerHandlers)

        // Act
        let olderReport = try await older.importPending()
        let leftByOlder = try await readableRows(inbox).map(\.id)
        let tombstonesAfterOlder = try await owner.tombstoneCount()
        let intentsAfterOlder = try await owner.allIntents().map(\.id)
        let newerReport = try await newer.importPending()
        let laneR = try await owner.allIntents().filter { $0.id != IntentID(sendS.id) }.sorted { $0.lane.position < $1.lane.position }

        // Assert
        #expect(olderReport.imported == [sendS.id])
        #expect(olderReport.waiting == [future.id, sendR.id])
        #expect(leftByOlder == [future.id, sendR.id])
        #expect(tombstonesAfterOlder == 1)
        #expect(intentsAfterOlder == [IntentID(sendS.id)])
        #expect(newerReport.imported == [future.id, sendR.id])
        #expect(laneR.map(\.id) == [IntentID(future.id), IntentID(sendR.id)])
        #expect(laneR.map(\.lane) == [1, 2].map { StoredLane.serial(text: LaneKey.room(roomR).encoded, position: $0) })
    }

    /// The inbox delete fails after import, the send and the room creation succeed and their intents are
    /// deleted, the owner dies; the next owner re-reads both rows and creates nothing: no second event, no
    /// second room, no stuck echo; a later pass that finds the rows gone prunes the tombstones (BB-A25 unit
    /// variant with the fake server; the full variant is W10.3's; attack R1-IC-10).
    @Test func reimportAfterSucceededIntentCreatesNothing() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let server = FakeServer()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: SilentSignals(), localImports: ImportTrigger())
        let room = try TestRooms.r()
        let send = try Command(
            SendCommand(room: room, body: "once", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        let create = try Command(CreateRoomCommand(key: "new-room"), lane: .independent, origin: .ui)
        _ = try await submitter.submit(send)
        _ = try await submitter.submit(create)
        let first = try EngineHarness(owner: try await fixture.owner(), server: server)
        let failingImporter = CommandImporter(
            inbox: FailingDeleteInbox(inbox, deletes: .fail), writer: first.owner.writer,
            handlers: try TestRegistry.handlers(kinds: first.kinds))
        let firstReport = try await failingImporter.importPending()
        let firstRun = first.startEngine()
        try await eventually("both intents succeed") { try await first.owner.allIntents().isEmpty }
        await firstRun.stop()
        await first.owner.release()
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server)
        let importer = CommandImporter(
            inbox: inbox, writer: second.owner.writer, handlers: try TestRegistry.handlers(kinds: second.kinds))

        // Act
        let secondReport = try await importer.importPending()
        let secondRun = second.startEngine()
        let intentsAfterReimport = try await second.owner.allIntents()
        await secondRun.stop()
        let tombstonesBeforePruning = try await second.owner.tombstoneCount()
        _ = try await importer.importPending()

        // Assert
        #expect(firstReport.imported == [send.id, create.id])
        #expect(secondReport.imported.isEmpty)
        #expect(secondReport.alreadyImported == [send.id, create.id])
        #expect(intentsAfterReimport.isEmpty)
        #expect(await server.timeline == ["once"])
        #expect(await server.rooms == ["new-room"])
        #expect(try await readableRows(inbox).isEmpty)
        #expect(tombstonesBeforePruning == 2)
        #expect(try await second.owner.tombstoneCount() == 0)
    }

    /// With more than a batch of commands in the inbox and every delete failing, a call imports the first batch
    /// and returns instead of re-reading the same rows forever; a later call finds them already imported and
    /// creates no second intent, and once deletes work again the rest is imported (backbone 4.2 "failed
    /// delete").
    @Test(.timeLimit(.minutes(1)))
    func failingDeleteAfterAFullBatchReturnsWithoutDuplicateIntents() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: SilentSignals(), localImports: ImportTrigger())
        let commands = try (0...CommandImporter.batchSize).map { index in
            try Command(CreateRoomCommand(key: "room-\(index)"), lane: .independent, origin: .ui)
        }
        for command in commands {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let failing = FailingDeleteInbox(inbox, deletes: .fail)
        let importer = CommandImporter(
            inbox: failing, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())))
        let firstBatch = commands.prefix(CommandImporter.batchSize).map(\.id)

        // Act
        let first = try await importer.importPending()
        let second = try await importer.importPending()
        let intentsWhileFailing = try await owner.allIntents().map(\.id)
        failing.setDeletes(.work)
        let third = try await importer.importPending()
        let intents = try await owner.allIntents().map(\.id)

        // Assert
        #expect(commands.count == 257)
        #expect(first.imported == firstBatch)
        #expect(first.alreadyImported.isEmpty)
        #expect(second.imported.isEmpty)
        #expect(second.alreadyImported == firstBatch)
        #expect(intentsWhileFailing.count == firstBatch.count)
        #expect(Set(intentsWhileFailing) == Set(firstBatch.map(IntentID.init)))
        #expect(third.alreadyImported == firstBatch)
        #expect(third.imported == [commands[CommandImporter.batchSize].id])
        #expect(intents.count == commands.count)
        #expect(Set(intents) == Set(commands.map { IntentID($0.id) }))
        #expect(try await readableRows(inbox).isEmpty)
    }

    /// Pins the importer's documented limitation: a full batch of rows this build leaves in the inbox (a
    /// newer build's kind in room R) hides a later send in room S, because every pass reads the oldest rows;
    /// the first build that knows the kind imports everything in order. Paging past the last `seq` read
    /// needs `entries(after:limit:)` on `InboxWriter`.
    @Test func fullBatchOfWaitingRowsHidesLaterLanes() async throws {
        // Arrange
        let fixture = try WorkFixture.fresh()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: SilentSignals(), localImports: ImportTrigger())
        let futures = try (1...CommandImporter.batchSize).map { index in
            try Command(FutureCommand(room: roomR, body: "future \(index)"), lane: .serial(.room(roomR)), origin: .ui)
        }
        let sendS = try Command(
            SendCommand(room: roomS, body: "other room", txnId: .generate()), lane: .serial(.room(roomS)), origin: .ui)
        for command in futures + [sendS] {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        let older = CommandImporter(inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: kinds))
        var newerHandlers = try TestRegistry.handlers(kinds: kinds)
        try newerHandlers.register(FutureHandler(creator: IntentCreator(kinds: kinds)))
        let newer = CommandImporter(inbox: inbox, writer: owner.writer, handlers: newerHandlers)

        // Act
        let olderReport = try await older.importPending()
        let intentsAfterOlder = try await owner.allIntents()
        let newerReport = try await newer.importPending()
        let intentsAfterNewer = try await owner.allIntents()

        // Assert
        #expect(olderReport.imported.isEmpty)
        #expect(olderReport.waiting == futures.map(\.id))
        #expect(intentsAfterOlder.isEmpty)
        #expect(newerReport.imported == futures.map(\.id) + [sendS.id])
        #expect(intentsAfterNewer.count == futures.count + 1)
        #expect(try await readableRows(inbox).isEmpty)
    }
}

/// The command origins the round-trip test covers.
enum OriginCase: CaseIterable, Sendable {
    /// `.ui`.
    case ui
    /// `.notificationResponse`.
    case notificationResponse
    /// `.agent`.
    case agent

    /// The origin.
    func origin() throws -> CommandOrigin {
        switch self {
        case .ui: .ui
        case .notificationResponse: .notificationResponse(try NotificationIdentifier("fab1.acct.store.reply.42"))
        case .agent: .agent
        }
    }
}
