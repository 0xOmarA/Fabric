import FabricCore
import FabricE2EE
import FabricNotify
import FabricStore
import FabricSync
import FabricTestScratchTesting
import Testing

/// AA-B10's deterministic gate (agent access 8.2 "Cost", 14): the journal costs its writes per arrival and nothing
/// that grows otherwise. The bench row measures the commit's time; this counts the statements the commit's projections
/// run, which do not vary between runs or machines.
@Suite(.scratchDirectory)
struct ArrivalJournalCostTests {
    /// The room.
    static let room = try! RoomId("!cost:example.org")
    /// The other member.
    static let alice = try! UserId("@alice:example.org")

    /// Live batches of 20 and of 40 messages from another member, each committed once with a grant and once without:
    /// the statements a grant adds grow by exactly 4 per arrival (the journal's held-row check, the epoch's
    /// insert-if-absent, the row's insert and its sequence read, the homeserver's time being known), so the 20 more
    /// arrivals of the larger batch cost exactly 80 more statements, and nothing else grows with the batch.
    @Test func arrivalJournalCostsFourStatementsPerArrival() async throws {
        // Arrange
        var added: [Int64] = []

        // Act
        for size in [20, 40] {
            var counts: [Int64] = []
            for recording in [ArrivalRecordingState.off, .recording] {
                counts.append(try await Self.projectionStatements(of: size, recording: recording))
            }
            added.append(counts[1] - counts[0])
        }

        // Assert
        #expect(added[1] - added[0] == 20 * 4)
    }

    /// The statements the projections run for one live batch of `size` messages in a fresh store whose journal is
    /// `recording`.
    static func projectionStatements(of size: Int, recording: ArrivalRecordingState) async throws -> Int64 {
        let batch = (0..<size).map { TestEvent.text("$c\($0)", from: Self.alice, "message \($0)") }
        let fixture = try await LedgerFixture.make(arrivals: ArrivalJournal(recording: ArrivalRecording(recording), clock: KnownServerClock()))
        try await fixture.createRoom(Self.room, members: [Self.alice], origin: LedgerOrigins.initialSkeleton())
        return try await fixture.write(LedgerOrigins.live(since: "s2")) { txn throws(StoreFailure) -> Int64 in
            _ = try LedgerFixture.syncMerge(Self.room, batch, limited: false, in: &txn)
            let before = txn.connectionExecutedStatements
            try txn.runProjections(Set(ProjectionStage.allCases), restrictedTo: .everything)
            return txn.connectionExecutedStatements - before
        }
    }
}

/// A homeserver clock that knows the time, as a running account's does after its first response.
struct KnownServerClock: FabricE2EE.HomeserverClock {
    /// A fixed instant.
    func now() -> Knowledge<ServerInstant> {
        .known(ServerInstant(milliseconds: 1_760_000_000_000))
    }
}
