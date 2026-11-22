import FabricAPI
import FabricCore
import FabricJSON
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricWork
import Testing

/// `sync.fillHistory` run by the intent engine against a scripted homeserver (DC 12.1, agent access 6.4): the kind
/// hands the command's gap to the owner's pagination controller as a `visibleGap` demand of the command's limit. The
/// scripted server is a weaker oracle; `FillHistoryRuntimeTests.fillHistoryRunsInWhicheverProcessOwns` runs the
/// production composition of both roles.
@Suite(.serialized, .scratchDirectory)
struct FillHistoryTests {
    /// A fill of a room's gap with a limit of 30 pages it as the interface's scroll does: one page of 250 placed right
    /// before the batch (events 141 to 390), the gap left older than them, and the intent succeeds.
    @Test func historyFillPagesTheCommandsGapUpToItsLimit() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "fh", head: 401))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let gap = try #require(try await fixture.shape().gaps.first?.id)
        let fill = try Self.fill(FillHistoryCommand(room: fixture.room.room, before: gap, limit: try HistoryFillLimit(30)), in: fixture)

        // Act
        let outcome = try await fill.run()
        let after = try await fixture.shape()

        // Assert
        #expect(outcome == .removed || outcome == .succeeded)
        #expect(await fixture.server.requests(.messages).count == 1)
        #expect(after.shape.main == [.gap(ShapeGap(backward: 141, forward: nil, cause: .limitedSync))] + (141...400).map(ShapeItem.event))
    }

    /// A command naming a gap that is not its room's (another room's, or one gone since) asks for nothing and
    /// succeeds, so a command can never page a room it does not name.
    @Test func historyFillOfAGapOutsideItsRoomSendsNothing() async throws {
        // Arrange
        let fixture = try await PaginationFixture.make(try ServerRoom(tag: "fo", head: 101))
        try await fixture.createRoom()
        try await fixture.applySync(try fixture.room.sync(since: nil, limit: 10, epoch: 1))
        let before = try await fixture.shape()
        let gap = try #require(before.gaps.first?.id)
        let fill = try Self.fill(FillHistoryCommand(room: try RoomId("!elsewhere:server.example"), before: gap, limit: try HistoryFillLimit(30)), in: fixture)

        // Act
        let outcome = try await fill.run()
        let after = try await fixture.shape()

        // Assert
        #expect(outcome == .removed || outcome == .succeeded)
        #expect(await fixture.server.requests(.messages).isEmpty)
        #expect(after.shape.main == before.shape.main)
    }

    /// The limit is 1 to 100, `read_messages`' page sizes; a stored payload outside them does not decode.
    @Test(arguments: [0, 101])
    func historyFillLimitOutsideOneToAHundredIsRefused(_ count: Int) throws {
        // Arrange
        let stored: JSONValue = ["room": "!r:server.example", "before": .number(JSONNumber(Int64(1))), "limit": .number(JSONNumber(Int64(count)))]
        let document = try JSONDocument.parse(stored.encoded())

        // Act
        let refusal: HistoryFillLimitError?
        do throws(HistoryFillLimitError) {
            _ = try HistoryFillLimit(count)
            refusal = nil
        } catch {
            refusal = error
        }
        let decoded = try? FillHistoryCommand(json: document.root)

        // Assert
        #expect(refusal == .outOfRange(count))
        #expect(decoded == nil)
    }

    /// `command` queued as a `sync.fillHistory` intent in `fixture`'s store, with the kind registered over the
    /// fixture's controller.
    static func fill(_ command: FillHistoryCommand, in fixture: PaginationFixture) throws -> QueuedFill {
        var kinds = fixture.kinds
        try kinds.register(FillHistoryKind(controller: fixture.controller, readers: fixture.readers))
        return QueuedFill(fixture: fixture, kinds: kinds, command: command)
    }
}

/// A history fill to queue and run.
struct QueuedFill {
    /// The fixture.
    let fixture: PaginationFixture
    /// Its kinds with `sync.fillHistory`.
    let kinds: IntentKindRegistry
    /// The command.
    let command: FillHistoryCommand

    /// Queues the intent, runs an engine until everything it set in motion waits, and returns the intent's outcome.
    func run() async throws -> IntentOutcome {
        let command = CommandID.random()
        let id = IntentID(command)
        let creator = IntentCreator(kinds: kinds)
        let payload = FillHistoryPayload(command: self.command)
        _ = try await fixture.write { txn throws(StoreFailure) in
            try creator.insert(
                NewIntent<FillHistoryKind>(
                    id: id, payload: payload, key: IdempotencyKey(kind: FillHistoryKind.id, command: command), source: .command(.ui), dependencies: [],
                    trace: .random()),
                in: &txn)
        }
        let engine = IntentEngine(
            writer: fixture.writer, readers: fixture.readers, feed: fixture.feed, kinds: kinds, conditions: AlwaysOnline(), time: fixture.time, jitter: .none)
        let watch = await engine.watch(id)
        _ = try await engine.runUntilQuiescent()
        await engine.stop()
        return await watch.outcome()
    }
}
