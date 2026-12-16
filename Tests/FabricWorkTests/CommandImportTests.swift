import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// Command submission and import (backbone 4.2, 4.3; DC 5.6; attacks R1-IC-10, R2-INTEGRITY-11,
/// R2-NOTIFICATIONS-18).
@Suite(.scratchDirectory) struct CommandImportTests {
    /// The origin a producer puts into a command's sealed envelope reaches the intent unchanged through the
    /// inbox and the import transaction, for every origin (R2-NOTIFICATIONS-18).
    @Test(arguments: OriginCase.allCases)
    func commandOriginRoundTripsThroughInboxAndImport(_ originCase: OriginCase) async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let origin = try originCase.origin()
        let submitter = InboxCommandSubmitter(
            inbox: try await fixture.inbox(role: .agent), account: fixture.account, role: .agent,
            signals: LocalOnlySignals(), localImports: ImportTrigger())
        let room = try TestRooms.r()
        let command = try Command(
            SendCommand(room: room, body: "reply", txnId: .generate()), lane: .serial(.room(room)), origin: origin)
        let owner = try await fixture.owner()
        let ownerInbox = try await fixture.inbox()
        let importer = CommandImporter(
            inbox: ownerInbox, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())), time: ManualTimeSource().timeSource)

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

    /// An imported agent-access command keeps its origin beside its payload, and a command withdrawn before import keeps
    /// the origin its inbox row carried, so its client still reads its end once the intent and the row are gone
    /// (agent access 4.3, 6.3; CR-W12-109); a command of another origin keeps nothing.
    @Test func agentCommandsKeepTheirOriginsWhetherImportedOrWithdrawn() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let origin = try OriginCase.agentAccess.origin()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(inbox: inbox, account: fixture.account, role: .agent, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let room = try TestRooms.r()
        let blocker = try Command(FutureCommand(room: room, body: "holds the lane"), lane: .serial(.room(room)), origin: .ui)
        let withdrawn = try Command(SendCommand(room: room, body: "withdrawn", txnId: .generate()), lane: .serial(.room(room)), origin: origin)
        let imported = try Command(SendCommand(room: try TestRooms.s(), body: "imported", txnId: .generate()), lane: .independent, origin: origin)
        let user = try Command(SendCommand(room: try TestRooms.s(), body: "user", txnId: .generate()), lane: .independent, origin: .ui)
        let withdrawal = try Command(WithdrawCommand(target: withdrawn.id), lane: .independent, origin: origin)
        for command in [blocker, withdrawn, imported, user, withdrawal] {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let importer = CommandImporter(
            inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())),
            time: ManualTimeSource().timeSource)

        // Act
        _ = try await importer.importPending()
        let kept = try await owner.readers.read { snapshot throws(StoreFailure) in
            try [withdrawn.id, imported.id, user.id].map { id throws(StoreFailure) -> CommandOrigin? in
                guard case .found(let command) = try AgentCommands.payload(of: id, in: snapshot) else {
                    return nil
                }
                return command.origin
            }
        }.value

        // Assert
        #expect(kept == [origin, origin, nil])
    }

    /// An older owner leaves a command of an unknown kind in the inbox with no tombstone and holds its lane:
    /// the known send behind it in room R waits in order, the send in room S is imported. A newer owner then
    /// imports both R rows in their order (BB-A30 unit variant; the two-build system variant runs in W10.3).
    @Test func unknownCommandKindStaysInInboxInOrder() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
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
        let older = CommandImporter(inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: kinds), time: ManualTimeSource().timeSource)
        var newerHandlers = try TestRegistry.handlers(kinds: kinds)
        try newerHandlers.register(FutureHandler(creator: IntentCreator(kinds: kinds)))
        let newer = CommandImporter(inbox: inbox, writer: owner.writer, handlers: newerHandlers, time: ManualTimeSource().timeSource)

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
    /// deleted once the engine is quiescent, the owner leaves; the next owner re-reads both rows and creates nothing:
    /// once its engine is quiescent there is no second event, no second room and no intent left; a later pass that
    /// finds the rows gone prunes the tombstones (BB-A25 with the fake server on a manual clock; attack R1-IC-10).
    @Test func reimportAfterSucceededIntentCreatesNothing() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let room = try TestRooms.r()
        let send = try Command(
            SendCommand(room: room, body: "once", txnId: .generate()), lane: .serial(.room(room)), origin: .ui)
        let create = try Command(CreateRoomCommand(key: "new-room"), lane: .independent, origin: .ui)
        _ = try await submitter.submit(send)
        _ = try await submitter.submit(create)
        let first = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let failingImporter = CommandImporter(
            inbox: FailingDeleteInbox(inbox, deletes: .fail), writer: first.owner.writer,
            handlers: try TestRegistry.handlers(kinds: first.kinds), time: time.timeSource)
        let firstReport = try await failingImporter.importPending()
        let firstEngine = first.engine()
        let firstState = try await firstEngine.runUntilQuiescent()
        let intentsAfterFirst = try await first.owner.allIntents()
        let rowsAfterFirst = try await readableRows(inbox).count
        await firstEngine.stop()
        await first.owner.release()
        let second = try EngineHarness(owner: try await fixture.owner(role: .host), server: server, time: time.timeSource)
        let importer = CommandImporter(
            inbox: inbox, writer: second.owner.writer, handlers: try TestRegistry.handlers(kinds: second.kinds),
            time: time.timeSource)

        // Act
        let secondReport = try await importer.importPending()
        let secondEngine = second.engine()
        let secondState = try await secondEngine.runUntilQuiescent()
        let intentsAfterReimport = try await second.owner.allIntents()
        await secondEngine.stop()
        let tombstonesBeforePruning = try await second.owner.tombstoneCount()
        _ = try await importer.importPending()

        // Assert
        #expect(firstReport.imported == [send.id, create.id])
        #expect(firstState == .waiting)
        #expect(intentsAfterFirst.isEmpty)
        #expect(rowsAfterFirst == 2)
        #expect(secondReport.imported.isEmpty)
        #expect(secondReport.alreadyImported == [send.id, create.id])
        #expect(secondState == .waiting)
        #expect(intentsAfterReimport.isEmpty)
        #expect(await server.timeline == ["once"])
        #expect(await server.rooms == ["new-room"])
        #expect(await server.requests(of: .send).count == 1)
        #expect(await server.requests(of: .createRoom).count == 1)
        #expect(try await readableRows(inbox).isEmpty)
        #expect(tombstonesBeforePruning == 2)
        #expect(try await second.owner.tombstoneCount() == 0)
        #expect(time.sleeperCount == 0)
    }

    /// `passEnds` counts every call of `importPending()` once it ended, after its deletes: a call that imported a command
    /// and one that found nothing add one each, and so does a call that threw because the owner had released the store.
    /// The one delete (the first call's) still read the generation from before that call.
    @Test func passEndsCountsEveryCallOnceItsDeletesRanHoweverItEnded() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let command = try Command(CreateRoomCommand(key: "counted"), lane: .independent, origin: .ui)
        _ = try await submitter.submit(command)
        let owner = try await fixture.owner()
        let watching = PassWatchingInbox(inbox)
        let importer = CommandImporter(
            inbox: watching, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())), time: ManualTimeSource().timeSource)
        watching.watch(importer.passEnds)

        // Act
        let before = importer.passEnds.generation
        let importing = try await importer.importPending()
        let afterImporting = importer.passEnds.generation
        let empty = try await importer.importPending()
        let afterEmpty = importer.passEnds.generation
        await owner.release()
        var fenced = false
        do {
            _ = try await importer.importPending()
        } catch .fenced {
            fenced = true
        } catch {
            Issue.record("the released owner's pass failed with \(error)")
        }
        let afterThrowing = importer.passEnds.generation

        // Assert
        #expect(importing.imported == [command.id])
        #expect(empty == ImportReport())
        #expect(fenced)
        #expect([before, afterImporting, afterEmpty, afterThrowing] == [0, 1, 2, 3])
        #expect(watching.generationsAtDeletes == [0])
    }

    /// With more than a page of commands in the inbox (a page of two rows here, `ImportPagingTests` pins the
    /// production page) and every delete failing, one call pages past the finished rows it cannot delete and imports
    /// all of them; a later call finds them already imported and creates no second intent; once deletes work again
    /// the rows leave the inbox, and the next call prunes their tombstones (backbone 4.2 "failed delete").
    @Test func failingDeletesArePagedPastWithoutDuplicateIntents() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let page = try ImportPageSize(2)
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let commands = try (0...page.rows).map { index in
            try Command(CreateRoomCommand(key: "room-\(index)"), lane: .independent, origin: .ui)
        }
        for command in commands {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let failing = FailingDeleteInbox(inbox, deletes: .fail)
        let importer = CommandImporter(
            inbox: failing, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())),
            time: ManualTimeSource().timeSource, pageSize: page)
        let ids = commands.map(\.id)

        // Act
        let first = try await importer.importPending()
        let second = try await importer.importPending()
        let intentsWhileFailing = try await owner.allIntents().map(\.id)
        let rowsWhileFailing = try await readableRows(inbox).count
        failing.setDeletes(.work)
        let third = try await importer.importPending()
        let tombstonesBeforePruning = try await owner.tombstoneCount()
        let fourth = try await importer.importPending()
        let intents = try await owner.allIntents().map(\.id)

        // Assert
        #expect(commands.count == 3)
        #expect(first.imported == ids)
        #expect(first.alreadyImported.isEmpty)
        #expect(second.imported.isEmpty)
        #expect(second.alreadyImported == ids)
        #expect(intentsWhileFailing.count == ids.count)
        #expect(Set(intentsWhileFailing) == Set(ids.map(IntentID.init)))
        #expect(rowsWhileFailing == ids.count)
        #expect(third.imported.isEmpty)
        #expect(third.alreadyImported == ids)
        #expect(tombstonesBeforePruning == Int64(ids.count))
        #expect(fourth == ImportReport())
        #expect(intents.count == ids.count)
        #expect(Set(intents) == Set(ids.map(IntentID.init)))
        #expect(try await readableRows(inbox).isEmpty)
        #expect(try await owner.tombstoneCount() == 0)
    }

    /// A full page of rows this build leaves in the inbox (a newer build's kind in room R) does not hide later
    /// rows: the older build pages past them and imports the send in room S, while the send in room R behind
    /// them keeps waiting in its lane; the first build that knows the kind imports room R in order (backbone
    /// 4.2, DC 5.6: an unknown kind holds only its own lane). The page holds two rows here.
    @Test func fullPageOfWaitingRowsDoesNotHideLaterLanes() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let page = try ImportPageSize(2)
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let futures = try (1...page.rows).map { index in
            try Command(FutureCommand(room: roomR, body: "future \(index)"), lane: .serial(.room(roomR)), origin: .ui)
        }
        let sendR = try Command(
            SendCommand(room: roomR, body: "after futures", txnId: .generate()), lane: .serial(.room(roomR)),
            origin: .ui)
        let sendS = try Command(
            SendCommand(room: roomS, body: "other room", txnId: .generate()), lane: .serial(.room(roomS)), origin: .ui)
        for command in futures + [sendR, sendS] {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        let older = CommandImporter(
            inbox: inbox, writer: owner.writer, handlers: try TestRegistry.handlers(kinds: kinds),
            time: ManualTimeSource().timeSource, pageSize: page)
        var newerHandlers = try TestRegistry.handlers(kinds: kinds)
        try newerHandlers.register(FutureHandler(creator: IntentCreator(kinds: kinds)))
        let newer = CommandImporter(
            inbox: inbox, writer: owner.writer, handlers: newerHandlers, time: ManualTimeSource().timeSource, pageSize: page)

        // Act
        let olderReport = try await older.importPending()
        let intentsAfterOlder = try await owner.allIntents().map(\.id)
        let leftByOlder = try await readableRows(inbox).map(\.id)
        let newerReport = try await newer.importPending()
        let laneR = try await owner.allIntents().filter { $0.id != IntentID(sendS.id) }
            .sorted { $0.lane.position < $1.lane.position }

        // Assert
        #expect(futures.count == page.rows)
        #expect(olderReport.imported == [sendS.id])
        #expect(olderReport.waiting == futures.map(\.id) + [sendR.id])
        #expect(intentsAfterOlder == [IntentID(sendS.id)])
        #expect(leftByOlder == futures.map(\.id) + [sendR.id])
        #expect(newerReport.imported == futures.map(\.id) + [sendR.id])
        #expect(laneR.map(\.id) == (futures + [sendR]).map { IntentID($0.id) })
        #expect(try await readableRows(inbox).isEmpty)
    }

    /// Another process submits a command while the importer pages through a full page of imported rows (two rows
    /// here): the page's last row stays in the inbox until the next page is read, so the new row is appended after it
    /// and the same call imports it (a reused `seq` before the cursor would be skipped).
    @Test func commandSubmittedBetweenPagesIsImportedByTheSameCall() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let page = try ImportPageSize(2)
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let commands = try (1...page.rows).map { index in
            try Command(CreateRoomCommand(key: "room-\(index)"), lane: .independent, origin: .ui)
        }
        for command in commands {
            _ = try await submitter.submit(command)
        }
        let late = try Command(CreateRoomCommand(key: "late"), lane: .independent, origin: .ui)
        let submitting = SubmittingBetweenPagesInbox(inbox, submitter: submitter, command: late)
        let owner = try await fixture.owner()
        let importer = CommandImporter(
            inbox: submitting, writer: owner.writer,
            handlers: try TestRegistry.handlers(kinds: try TestRegistry.kinds(server: FakeServer())),
            time: ManualTimeSource().timeSource, pageSize: page)

        // Act
        let report = try await importer.importPending()

        // Assert
        let expectedPlacement = InboxAppend.appended(InboxSequence(value: Int64(page.rows + 1)))
        #expect(submitting.submissions == [.success(CommandReceipt(id: late.id, placement: expectedPlacement))])
        #expect(report.imported == commands.map(\.id) + [late.id])
        #expect(try await owner.allIntents().count == commands.count + 1)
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
    /// `.agentAccess` (agent access 6.3).
    case agentAccess

    /// The origin.
    func origin() throws -> CommandOrigin {
        switch self {
        case .ui: .ui
        case .notificationResponse: .notificationResponse(try NotificationIdentifier("fab1.acct.store.reply.42"))
        case .agent: .agent
        case .agentAccess:
            .agentAccess(
                AgentAccessOrigin(
                    client: try ClientKey(bytes: Array(repeating: 1, count: 16)), tool: try CommandTag("send_message"),
                    arguments: try ArgumentDigest(bytes: Array(repeating: 2, count: 32))))
        }
    }
}
