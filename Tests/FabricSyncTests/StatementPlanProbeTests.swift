import FabricStore
import Foundation
import Testing

/// The probe behind `StatementPlanTests` (DC 2.2, lint L11).
struct StatementPlanProbeTests {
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

    /// A probe over two small tables.
    private static func probe() throws -> StatementPlanProbe {
        let folder = FileManager.default.temporaryDirectory.appending(path: "fabric-probe-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try StatementPlanProbe(
            at: folder.appending(path: "probe.sqlite"),
            creating: [
                "CREATE TABLE big (id INTEGER PRIMARY KEY, payload ANY) STRICT",
                "CREATE TABLE small (id INTEGER PRIMARY KEY) STRICT",
            ])
    }
}
