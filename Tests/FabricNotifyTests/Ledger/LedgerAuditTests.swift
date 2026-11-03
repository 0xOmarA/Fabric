import FabricCore
import FabricNotify
import FabricStore
import FabricTestScratchTesting
import Testing

/// The ledger's projection audit (PN 1.7.11, attack R1-IC-01): a missing candidate is detectable and repaired.
@Suite(.scratchDirectory)
struct LedgerAuditTests {
    /// The sender.
    static let alice = try! UserId("@alice:example.org")
    /// The room.
    static let room = try! RoomId("!audited:example.org")

    /// The ledger's mismatches of an audit of the room.
    static func ledgerMismatches(_ audit: ProjectionAudit) async throws -> [ProjectionMismatch] {
        try await audit.audit([.room(room)]).mismatches.filter { $0.projection == NotificationLedger.name }
    }

    /// Every event placed in main at or above the horizon has exactly one candidate: deleting one makes the audit
    /// report the room, and the audit's repair inserts it again as a quiet catch-up placement (summarised in a group
    /// room, never a live alert), after which the audit is clean.
    @Test func ledgerAuditFindsAMissingCandidate() async throws {
        // Arrange
        let fixture = try await LedgerFixture.make()
        try await fixture.createRoom(Self.room, members: [Self.alice, try UserId("@bob:example.org")])
        try await fixture.sync(Self.room, [.text("$a", from: Self.alice, "a"), .text("$b", from: Self.alice, "b"), .text("$c", from: Self.alice, "c")], origin: LedgerOrigins.live())
        let audit = ProjectionAudit(registry: try ProjectionRegistry(fixture.projections), readers: fixture.readers)
        let clean = try await Self.ledgerMismatches(audit)
        let missing = try #require(try await fixture.eventNid(try EventId("$b")))
        try await fixture.write(.commandImport(.random())) { txn throws(StoreFailure) in
            try txn.execute(TestCandidateDelete.subject, missing.value, effect: .bookkeeping)
        }

        // Act
        let report = try await audit.audit([.room(Self.room)])
        let damaged = report.mismatches.filter { $0.projection == NotificationLedger.name }
        _ = try await audit.repair(report, writer: fixture.writer, context: CommitContext(attention: .none, now: fixture.instants.now, receivedAt: fixture.instants.now), trace: .random())
        let repaired = try await Self.ledgerMismatches(audit)
        let restored = try await fixture.candidate(Self.room, try EventId("$b"))

        // Assert
        #expect(clean.isEmpty)
        #expect(damaged.map(\.scope) == [.room(Self.room)])
        #expect(repaired.isEmpty)
        #expect(restored?.placement == .bootstrap)
        #expect(restored?.arrival == .catchUp)
        #expect(restored?.state == .summarised)
        await fixture.release()
    }
}

/// Deletes a candidate by subject (a test's injected damage).
enum TestCandidateDelete: StoreStatement {
    /// By subject.
    case subject

    /// The subject.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "DELETE FROM notify_candidate WHERE subject_nid = ?1" }
    /// `notify`.
    var module: SchemaModuleID { .notify }
}
