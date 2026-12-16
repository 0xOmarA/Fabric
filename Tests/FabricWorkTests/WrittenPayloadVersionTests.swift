import FabricCore
import FabricStore
import FabricTestScratchTesting
import FabricTestStore
import FabricTestTime
import FabricWork
import Testing

/// Commands and intent rows are written at the lowest payload version that expresses them, not the build's current
/// version (backbone 4.2): an older build keeps importing and running what it reads and holds only what it cannot. A
/// payload claimed at a version that cannot express it is the mistake this rule must never make; what the importer and the
/// engine do with one is pinned here.
@Suite(.scratchDirectory) struct WrittenPayloadVersionTests {
    /// Commands without the gate are written at version 1 and the gated one at 2; an older importer that reads version 1
    /// imports the version 1 commands, leaves the gated one in the inbox with the command behind it on its lane, and
    /// imports the other room's; the newer importer then imports the two it left, in the lane's order.
    @Test func aCommandIsWrittenAtTheLowestVersionThatExpressesIt() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let plain = try Command(VersionedCommand(room: roomR, body: "plain", gated: false), lane: .serial(.room(roomR)), origin: .ui)
        let gated = try Command(VersionedCommand(room: roomR, body: "gated", gated: true), lane: .serial(.room(roomR)), origin: .ui)
        let behind = try Command(VersionedCommand(room: roomR, body: "behind", gated: false), lane: .serial(.room(roomR)), origin: .ui)
        let other = try Command(VersionedCommand(room: roomS, body: "other", gated: false), lane: .serial(.room(roomS)), origin: .ui)
        for command in [plain, gated, behind, other] {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        var olderHandlers = try TestRegistry.handlers(kinds: kinds)
        try olderHandlers.register(VersionOneCommandHandler(creator: IntentCreator(kinds: kinds)))
        var newerHandlers = try TestRegistry.handlers(kinds: kinds)
        try newerHandlers.register(VersionedCommandHandler(creator: IntentCreator(kinds: kinds)))
        let older = CommandImporter(inbox: inbox, writer: owner.writer, handlers: olderHandlers, time: ManualTimeSource().timeSource)
        let newer = CommandImporter(inbox: inbox, writer: owner.writer, handlers: newerHandlers, time: ManualTimeSource().timeSource)

        // Act
        let olderReport = try await older.importPending()
        let leftByOlder = try await readableRows(inbox).map(\.id)
        let newerReport = try await newer.importPending()
        let laneR = try await owner.allIntents().filter { $0.id != IntentID(other.id) }.sorted { $0.lane.position < $1.lane.position }

        // Assert
        #expect([plain, gated, behind, other].map(\.payloadVersion.value) == [1, 2, 1, 1])
        #expect(olderReport.imported == [plain.id, other.id])
        #expect(olderReport.waiting == [gated.id, behind.id])
        #expect(leftByOlder == [gated.id, behind.id])
        #expect(newerReport.imported == [gated.id, behind.id])
        #expect(laneR.map(\.id) == [plain, gated, behind].map { IntentID($0.id) })
    }

    /// A row without the version 3 channel is written at version 2, which the older build reads: its engine sends it and
    /// the other room's send, and holds the version 3 row and the send behind it on its lane, unchanged. The newer build
    /// then reads the version 3 row and sends it before what waited for it.
    @Test func anIntentIsWrittenAtTheLowestVersionThatExpressesItAndAnOlderBuildRunsIt() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        var newerKinds = IntentKindRegistry()
        try newerKinds.register(VersionedKindV3(server: server))
        try newerKinds.register(SendKind(server: server))
        let older = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let plain = newIntent(VersionedKindV3.self, VersionedPayloadV3(room: roomR, text: "plain", priority: 1, channel: nil))
        let gated = newIntent(VersionedKindV3.self, VersionedPayloadV3(room: roomR, text: "gated", priority: 1, channel: "secure"))
        let behind = newIntent(SendKind.self, SendPayload(room: roomR, body: "behind", txnId: .generate()))
        let other = newIntent(SendKind.self, SendPayload(room: roomS, body: "other room", txnId: .generate()))
        let newerCreator = IntentCreator(kinds: newerKinds)
        for versioned in [plain, gated] {
            _ = try await older.owner.write { txn throws(StoreFailure) in try newerCreator.insert(versioned, in: &txn) }
        }
        for send in [behind, other] {
            _ = try await older.insert(send)
        }
        let written = [try await older.owner.header(plain.id).payloadVersion, try await older.owner.header(gated.id).payloadVersion]

        // Act
        let olderEngine = older.engine()
        _ = try await olderEngine.runUntilQuiescent()
        await olderEngine.stop()
        let timelineAfterOlder = await server.timeline
        let gatedAfterOlder = try await older.owner.header(gated.id)
        let behindAfterOlder = try await older.owner.header(behind.id)
        await older.owner.release()
        let newer = EngineHarness(
            owner: try await fixture.owner(role: .host), kinds: newerKinds, conditions: TestConditions(), time: time.timeSource)
        let newerEngine = newer.engine()
        _ = try await newerEngine.runUntilQuiescent()
        let rowsAfterNewer = try await newer.owner.allIntents()
        await newerEngine.stop()

        // Assert
        #expect(written == [2, 3])
        #expect(Set(timelineAfterOlder) == ["plain sent by version 2", "other room"])
        #expect(gatedAfterOlder.payloadVersion == 3)
        #expect(gatedAfterOlder.attempts == 0)
        #expect(behindAfterOlder.step == SendStep.compose.rawValue)
        #expect(Array(await server.timeline.dropFirst(2)) == ["gated sent by version 3 on secure", "behind"])
        #expect(rowsAfterNewer.isEmpty)
    }

    /// A command written at version 1 whose payload version 1 cannot decode is left in the inbox by the importer that
    /// reads version 1, and the command behind it on its lane waits with it, while another lane's command is imported:
    /// nothing is dropped, and nothing behind it runs ahead of it.
    @Test func aVersionOneCommandThatDoesNotDecodeStaysInTheInboxAndHoldsItsLane() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        let inbox = try await fixture.inbox()
        let submitter = InboxCommandSubmitter(
            inbox: inbox, account: fixture.account, role: .app, signals: LocalOnlySignals(), localImports: ImportTrigger())
        let miswritten = try Command(MiswrittenCommand(room: roomR), lane: .serial(.room(roomR)), origin: .ui)
        let behind = try Command(VersionedCommand(room: roomR, body: "behind", gated: false), lane: .serial(.room(roomR)), origin: .ui)
        let other = try Command(VersionedCommand(room: roomS, body: "other", gated: false), lane: .serial(.room(roomS)), origin: .ui)
        for command in [miswritten, behind, other] {
            _ = try await submitter.submit(command)
        }
        let owner = try await fixture.owner()
        let kinds = try TestRegistry.kinds(server: FakeServer())
        var handlers = try TestRegistry.handlers(kinds: kinds)
        try handlers.register(VersionOneCommandHandler(creator: IntentCreator(kinds: kinds)))
        let importer = CommandImporter(inbox: inbox, writer: owner.writer, handlers: handlers, time: ManualTimeSource().timeSource)

        // Act
        let first = try await importer.importPending()
        let second = try await importer.importPending()
        let left = try await readableRows(inbox).map(\.id)

        // Assert
        #expect(miswritten.payloadVersion.value == 1)
        #expect(first.imported == [other.id])
        #expect(first.waiting == [miswritten.id, behind.id])
        #expect(second.imported.isEmpty)
        #expect(left == [miswritten.id, behind.id])
        #expect(try await owner.allIntents().map(\.id) == [IntentID(other.id)])
    }

    /// An intent row at version 1 whose payload version 1 cannot decode is a corrupt row to the engine that reads
    /// version 1. The engine records a local fault and holds that room's lane until the failed intent is dismissed.
    /// The other room's send goes through while the first room waits.
    @Test func aVersionOneIntentThatDoesNotDecodeFailsAsALocalFault() async throws {
        // Arrange
        let fixture = try await WorkFixture.fresh()
        let server = FakeServer()
        let time = ManualTimeSource()
        let roomR = try TestRooms.r()
        let roomS = try TestRooms.s()
        var newerKinds = IntentKindRegistry()
        try newerKinds.register(MiswrittenVersionedKind())
        let older = try EngineHarness(owner: try await fixture.owner(), server: server, time: time.timeSource)
        let miswritten = newIntent(MiswrittenVersionedKind.self, RoomOnlyPayload(room: roomR))
        let behind = newIntent(SendKind.self, SendPayload(room: roomR, body: "behind", txnId: .generate()))
        let other = newIntent(SendKind.self, SendPayload(room: roomS, body: "other room", txnId: .generate()))
        let newerCreator = IntentCreator(kinds: newerKinds)
        _ = try await older.owner.write { txn throws(StoreFailure) in try newerCreator.insert(miswritten, in: &txn) }
        for send in [behind, other] {
            _ = try await older.insert(send)
        }

        // Act
        let engine = older.engine()
        _ = try await engine.runUntilQuiescent()
        let row = try await older.owner.header(miswritten.id)
        let waiting = try await older.owner.header(behind.id)
        let sendsBeforeDismissal = await server.timeline
        let dismissal = try await engine.cancel(miswritten.id)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()

        // Assert
        #expect(row.payloadVersion == 1)
        #expect(row.state == .failed)
        #expect(row.terminalReason == .known(.localFault))
        #expect(waiting.state == .pending)
        #expect(sendsBeforeDismissal == ["other room"])
        #expect(dismissal == .cancelled)
        #expect(await server.timeline == ["other room", "behind"])
    }
}
