import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import FabricTestStore
import Foundation
import Testing

/// Check plans on the same connection settings and constraints as the store (DC 2.2).
@Suite(.scratchDirectory)
struct StatementPlanProbeTests {
    /// A migration step that rebuilds a table (`DROP TABLE` then the same `CREATE TABLE` its module's creation holds,
    /// with an `UPDATE` of another table) builds into one table with the step's columns, whatever the order the literals
    /// were found in; a statement over the rebuilt table prepares.
    @Test func aRebuiltTableIsCreatedOnceAndItsDropIsNotRun() throws {
        // Arrange
        let table = "CREATE TABLE notice (session TEXT NOT NULL, sender INTEGER NOT NULL, PRIMARY KEY (session, sender)) STRICT, WITHOUT ROWID"
        let ddl = [
            "CREATE TABLE other (id INTEGER PRIMARY KEY, reason INTEGER NOT NULL) STRICT", table,
            "DROP TABLE IF EXISTS notice", table, "UPDATE other SET reason = 1 WHERE reason = 4",
        ]

        // Act
        let probe = try StatementPlanProbe(at: try TestScratch.newFolder(named: "probe").appending(path: "probe.sqlite"), creating: ddl)
        defer { probe.close() }
        let read = probe.prepare("SELECT session FROM notice WHERE session = ?1 AND sender = ?2")

        // Assert
        #expect(read == .prepared)
    }

    /// Full scans written through aliases, with and without `AS` and in a comma join, are attributed to their
    /// tables, while an indexed lookup scans nothing.
    @Test func aliasedScansAreAttributedToTheirTables() throws {
        // Arrange
        let probe = try Self.probe()
        defer { probe.close() }

        // Act
        let withAs = try probe.plan("SELECT count(*) FROM big AS b WHERE b.payload > 3")
        let bare = try probe.plan("SELECT count(*) FROM big b WHERE b.payload > 3")
        let commaJoin = try probe.plan("SELECT s.id FROM small AS s, big b WHERE s.id = 1 AND b.payload > 3")
        let lookup = try probe.plan("SELECT payload FROM big WHERE id = ?")

        // Assert
        #expect(withAs.scannedTables == ["big"])
        #expect(bare.scannedTables == ["big"])
        #expect(commaJoin.scannedTables == ["big"])
        #expect(lookup.scannedTables.isEmpty)
    }

    /// The probe's connection refuses double-quoted string literals and accepts the same statement with single
    /// quotes.
    @Test func doubleQuotedLiteralIsRefusedAndSingleQuotedIsPrepared() throws {
        // Arrange
        let probe = try Self.probe()
        defer { probe.close() }

        // Act
        let doubleQuoted = probe.prepare("SELECT id FROM big WHERE payload = \"x\"")
        let singleQuoted = probe.prepare("SELECT id FROM big WHERE payload = 'x'")

        // Assert
        #expect(doubleQuoted != .prepared)
        #expect(singleQuoted == .prepared)
    }

    /// Building a probe commits its schema once, however many statements it holds: a probe over forty tables and
    /// forty indexes syncs its log exactly as often as a probe over one table (once when the power-safe connection
    /// opens, once for the schema), and every table and index exists afterwards.
    @Test func schemaOfEightyStatementsSyncsTheLogAsOftenAsOneStatement() throws {
        // Arrange
        let manyFolder = try TestScratch.newFolder(named: "many")
        let oneFolder = try TestScratch.newFolder(named: "one")
        let manyWorld = try TestStorage.world(at: manyFolder)
        let oneWorld = try TestStorage.world(at: oneFolder)
        let many = (0..<40).flatMap { index in
            ["CREATE TABLE t\(index) (id INTEGER PRIMARY KEY, payload ANY) STRICT", "CREATE INDEX t\(index)_payload ON t\(index) (payload)"]
        }

        // Act
        let manyProbe = try StatementPlanProbe(at: manyFolder.appending(path: "probe.sqlite"), creating: many)
        defer { manyProbe.close() }
        let oneProbe = try StatementPlanProbe(at: oneFolder.appending(path: "probe.sqlite"), creating: [many[0]])
        defer { oneProbe.close() }
        let lastIndexUse = try manyProbe.plan("SELECT id FROM t39 WHERE payload = ?")

        // Assert
        #expect(manyWorld.ledger.syncs(of: .wal) == 2)
        #expect(manyWorld.ledger.syncs(of: .wal, strength: .full) == 2)
        #expect(oneWorld.ledger.syncs(of: .wal) == 2)
        #expect(lastIndexUse.details.contains { $0.contains("USING COVERING INDEX t39_payload") }, "\(lastIndexUse.details)")
    }

    /// A probe over two small tables.
    private static func probe() throws -> StatementPlanProbe {
        let folder = try TestScratch.newFolder(named: "probe")
        return try StatementPlanProbe(
            at: folder.appending(path: "probe.sqlite"),
            creating: [
                "CREATE TABLE big (id INTEGER PRIMARY KEY, payload ANY) STRICT",
                "CREATE TABLE small (id INTEGER PRIMARY KEY) STRICT",
            ])
    }
}
