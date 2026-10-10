import FabricCore
import FabricStore
import FabricTestScratchTesting
import Foundation
import Testing

/// The BB-A9 harness: the `incrementalProjectionsEqualRebuild` driver every integration scenario runs (the
/// integration fixtures' `ScenarioAudit` audits each store a scenario opened, every interned room and `.account`,
/// once the scenario ends).
///
/// A weaker oracle (the rebuild is Fabric's own); in integration packages it always runs beside a
/// third-party state oracle. Here it is checked to pass on consistent rows and to catch a wrong stored row.
@Suite(.scratchDirectory)
struct ProjectionAuditTests {
    /// BB-A9 driver: after 120 seeded random writes across five rooms, every room's incrementally maintained projection
    /// has the digest of its rebuild, so the audit covers five scopes and finds no mismatch.
    @Test func incrementalProjectionsEqualRebuild() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let registry = try ProjectionRegistry([RoomTotals()])
        let writer = try await fixture.writer(registry: registry)
        let rooms = try (0..<5).map { try RoomId("!room\($0):example.org") }
        var generator = SeededGenerator(seed: 0x5EED)
        for index in 0..<120 {
            let room = rooms[Int.random(in: 0..<rooms.count, using: &generator)]
            try await writer.insertProbe(room: room.rawValue, label: "item \(index)", amount: Int64.random(in: -50...50, using: &generator))
        }
        let audit = ProjectionAudit(registry: registry, readers: try fixture.readers(connections: 2))

        // Act
        let report = try await audit.audit(rooms.map(DirtyScope.room))

        // Assert
        #expect(report.scopesAudited == 5)
        #expect(report.mismatches == [])
    }

    /// The audit catches a stored row forced to a wrong value and names only the damaged room and projection; its
    /// repair rewrites the row to the rebuilt value with a dirty mark for that room alone.
    @Test func auditReportsAWrongStoredRowAndRepairRestoresTheRebuild() async throws {
        // Arrange
        let fixture = try StoreFixture.fresh()
        let registry = try ProjectionRegistry([RoomTotals()])
        let writer = try await fixture.writer(registry: registry)
        let damaged = try RoomId("!damaged:example.org")
        let healthy = try RoomId("!healthy:example.org")
        try await writer.insertProbe(room: damaged.rawValue, label: "a", amount: 4)
        try await writer.insertProbe(room: healthy.rawValue, label: "b", amount: 6)
        _ = try await writer.write(.commandImport(StoreFixture.trace), context: StoreFixture.context) { txn throws(StoreFailure) in
            try txn.execute(ProbeTotalForce.room, Parameters(damaged.rawValue, Int64(999)), effect: .bookkeeping)
        }
        let readers = try fixture.readers()
        let audit = ProjectionAudit(registry: registry, readers: readers)

        // Act
        let report = try await audit.audit([.room(damaged), .room(healthy)])
        let repairs = try await audit.repair(report, writer: writer, context: StoreFixture.context, trace: StoreFixture.trace)
        let after = try await audit.audit([.room(damaged), .room(healthy)])

        // Assert
        #expect(report.mismatches.map(\.scope) == [.room(damaged)])
        #expect(report.mismatches.map(\.projection) == [RoomTotals.name])
        #expect(repairs.map(\.changes) == [DirtySet([.summary: [.room(damaged)]])])
        #expect(after.mismatches == [])
        #expect(try await readers.read { snapshot throws(StoreFailure) in try snapshot.query(ProbeTotals.stored, damaged.rawValue) }.value
            == [ProbeTotalRow(room: damaged.rawValue, total: 4)])
    }
}

/// A deterministic generator for reproducible random scenarios (SplitMix64).
struct SeededGenerator: RandomNumberGenerator {
    /// The state.
    private var state: UInt64

    /// A generator starting at `seed`.
    init(seed: UInt64) {
        state = seed
    }

    /// The next value.
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
