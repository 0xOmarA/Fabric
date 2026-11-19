import FabricCore
import FabricStore
import FabricSync
import FabricTestScratchTesting
import FabricTestTime
import FabricWork
import Foundation
import Testing

/// A command an older or another build queued (U-A-1, DESIGN 3.12.3): a message in the inbox with no stamp (a build before
/// inbox version 2 wrote it) or another build's stamp is held when it is imported, never sent by itself, with "Not sent: it
/// was written in an older version of Fabric"; Send Now sends it once. A message this build stamped waits its hour from
/// its writing, not from its import. The real kinds run on the harness's manual clocks.
@Suite(.serialized, .scratchDirectory)
struct OlderBuildCommandsTests {
    /// No stamp, or another build's: held at import, nothing reaches the server online, and its row says an older version
    /// wrote it.
    @Test(arguments: [OlderWriter.noStamp, .anotherBuild, .newerBuild])
    func aMessageAnOlderVersionQueuedIsHeldNotSent(_ writer: OlderWriter) async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let send = try SendHarness.text("from build 6")
        let run = try await PathRun.start(harness, path: .satisfied)

        // Act
        let intent = try await Self.queue(send, stamp: writer.stamp(harness), in: harness)
        try await run.settle()
        let state = try await harness.intent(intent)
        let rows = try await OutgoingRepository(readers: harness.readers, submissions: OutgoingSubmissions(), inbox: .none).items(in: SendHarness.room)
        await run.stop()

        // Assert
        #expect(state.isHeld)
        #expect(harness.server.puts.isEmpty)
        #expect(rows.first { $0.transaction == send.transaction }?.writtenInOlderVersion == true)
    }

    /// A reaction an older version queued, on a message of the room: held at import, nothing reaches the server, and the
    /// message carries it as a held reaction an older version wrote.
    @Test func aReactionAnOlderVersionQueuedIsHeldOnItsMessage() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let reaction = try SendFailureTests.reaction(to: HeldAct.target, key: "👍")
        let run = try await PathRun.start(harness, path: .satisfied)

        // Act
        let intent = try await Self.queue(reaction, stamp: nil, in: harness)
        try await run.settle()
        let state = try await harness.intent(intent)
        let marks = try await harness.read { snapshot throws(StoreFailure) in try OutgoingHeld.relations(in: SendHarness.room, in: snapshot) }
        await run.stop()

        // Assert
        #expect(state.isHeld)
        #expect(harness.server.puts.isEmpty)
        #expect(marks[HeldAct.target]?.kind == .reaction)
        #expect(marks[HeldAct.target]?.writtenInOlderVersion == true)
    }

    /// Send Now on a message an older version queued sends it once.
    @Test func sendNowSendsAnOlderVersionsMessageOnce() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let send = try SendHarness.text("from build 6")
        let run = try await PathRun.start(harness, path: .satisfied)
        let intent = try await Self.queue(send, stamp: nil, in: harness)
        try await run.settle()

        // Act
        try await harness.submit(RetryOutgoingCommand(room: SendHarness.room, item: send.transaction))
        try await run.settle()
        await harness.time.advance(by: .seconds(61))
        try await run.settle()
        let state = try await harness.intent(intent)
        await run.stop()

        // Assert
        #expect(!state.isHeld)
        #expect(harness.server.puts.filter { $0.transaction == send.transaction }.count == 1)
    }

    /// A message this build wrote offline, imported only 50 minutes later (the owner was not running): its hour runs from
    /// its writing, so it is held ten minutes after the import, and not one second before.
    @Test func aMessageThisBuildWroteWaitsItsHourFromItsWriting() async throws {
        // Arrange
        let harness = try await HeldAct.harness()
        let send = try SendHarness.text("written before the owner ran")
        let written = CommandStamping(build: CommandStamping.unbuilt, clock: harness.bound.clock)
        let stamp = Self.stamp(of: written)
        await harness.time.advance(by: .seconds(3_000))
        let intent = try await Self.queue(send, stamp: stamp, in: harness)
        let run = try await PathRun.start(harness)

        // Act
        await harness.time.advance(by: .seconds(599))
        try await run.settle()
        let short = try await harness.intent(intent)
        await harness.time.advance(by: .seconds(1))
        try await run.settle()
        let atTheHour = try await harness.intent(intent)
        await run.stop()

        // Assert
        #expect(short.state == .pending)
        #expect(atTheHour.isHeld)
    }

    /// Appends `send` to the harness's inbox as a writer stamping `stamp` would, then imports it; returns its intent.
    @discardableResult
    static func queue(_ send: SendRoomEventCommand, stamp: InboxStamp?, in harness: SendHarness) async throws -> IntentID {
        let command = try Command(send, lane: send.queue, origin: .ui)
        _ = try await harness.inbox.append(command.inboxCommand(writtenBy: .app, stamp: stamp))
        _ = try await harness.importer.importPending()
        return IntentID(command.id)
    }

    /// The stamp `stamping` writes now, read back from a command it stamps.
    static func stamp(of stamping: CommandStamping) -> InboxStamp {
        stamping.stamp()
    }
}

/// Who wrote a queued command, for the importer of this build.
enum OlderWriter: String, Sendable, CustomTestStringConvertible {
    /// A build before inbox version 2: no stamp.
    case noStamp
    /// Another build: its own stamp.
    case anotherBuild
    /// A newer build, a second ago, with every clock (the person opened an older copy after a newer one): its stamp is
    /// another build's, whatever its time says.
    case newerBuild

    /// The name in the test's arguments.
    var testDescription: String { rawValue }

    /// The stamp that writer leaves.
    func stamp(_ harness: SendHarness) -> InboxStamp? {
        switch self {
        case .noStamp: nil
        case .anotherBuild: InboxStamp(wall: MacClock.reference.milliseconds, boot: nil, continuous: nil, build: [6, 6, 6])
        case .newerBuild:
            CommandStamping(build: [12, 12, 12], clock: harness.bound.clock).stamp()
        }
    }
}
