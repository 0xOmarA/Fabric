import FabricSQLite
import FabricStore
import FabricTestScratch
import FabricTestScratchTesting
import Foundation
import Testing

/// Lint L11 (DC 2.2, C7): every SQL text in `Sources/` prepares against a store holding every schema module's
/// tables, on a connection opened exactly as production opens it, and no statement tagged hot scans a table
/// of `scripts/large-tables.txt`.
///
/// The scratch store is built from the creation DDL the sources themselves declare, so a module added by a
/// later package joins it without editing this suite, and a statement that refers to a table or column its
/// module does not create fails here.
@Suite(.scratchDirectory)
struct StatementPlanTests {
    /// Every statement of every target prepares with double-quoted literals off and defensive mode on; a
    /// double-quoted literal and a write to the schema table are refused on the same connection, so the
    /// switches are really in force.
    @Test func everyStatementPreparesUnderDqsOffAndDefensive() throws {
        // Arrange
        let sources = try SourceStatements.scan(root: Repository.root)
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }

        // Act
        let refused = sources.statements.compactMap { statement -> String? in
            guard case .refused(let reason) = probe.prepare(statement.sql) else {
                return nil
            }
            return "\(statement.file): \(reason): \(statement.sql)"
        }
        let safety = try probe.safety()
        let doubleQuoted = probe.prepare("SELECT \"not a string\" FROM room_ref")
        let schemaWrite = probe.prepare("UPDATE sqlite_schema SET sql = '' WHERE name = 'room_ref'")

        // Assert
        #expect(refused.isEmpty, "\(refused.joined(separator: "\n"))")
        #expect(sources.statements.count > 60)
        #expect(sources.emptySQLBodies == ["Sources/FabricStore/Statements/StoreStatement.swift"])
        #expect(sources.mixedHeat.isEmpty)
        #expect(safety.doubleQuotedStringsInDML == .off)
        #expect(safety.doubleQuotedStringsInDDL == .off)
        #expect(safety.defensive == .on)
        #expect(doubleQuoted != .prepared)
        #expect(schemaWrite != .prepared)
    }

    /// No hot statement's query plan scans `event`, `timeline_item`, `room_state`, `receipt`, `event_relation`,
    /// `search_doc` or `room_member` in full; an aliased full scan of `event` is recognised as one, so the
    /// check cannot be bypassed by an alias.
    @Test func hotStatementsNeverScanLargeTables() throws {
        // Arrange
        let sources = try SourceStatements.scan(root: Repository.root)
        let largeTables = try LargeTables.read()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let hot = sources.statements.filter { $0.heat == .hot }

        // Act
        let scans = try hot.compactMap { statement -> String? in
            let scanned = try probe.plan(statement.sql).scannedTables.intersection(largeTables)
            return scanned.isEmpty ? nil : "\(statement.file) scans \(scanned.sorted()): \(statement.sql)"
        }
        let aliasedScan = try probe.plan("SELECT count(*) FROM event AS e WHERE e.origin_ts > ?")

        // Assert
        #expect(scans.isEmpty, "\(scans.joined(separator: "\n"))")
        #expect(hot.count >= 12)
        #expect(largeTables == ["event", "timeline_item", "room_state", "receipt", "event_relation", "search_doc", "room_member"])
        #expect(aliasedScan.scannedTables == ["event"])
    }

    /// Law 11 for member names (DC 10.1): the read of a commit's member keys (`ChangedMemberQuery`) seeks
    /// `room_state_by_commit` and the read of the members sharing a name (`MemberNameInputQuery`) seeks
    /// `room_member_by_name` once per name, with the names as the outer loop, so neither walks the room.
    @Test func memberNameReadsSeekTheirIndexes() throws {
        // Arrange
        let sources = try SourceStatements.scan(root: Repository.root)
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let names = sources.statements.filter { $0.file.hasSuffix("Summaries/MemberDisplayStatements.swift") }
        let changed = names.filter { $0.sql.contains("FROM room_state") }
        let sharing = names.filter { $0.sql.contains("json_each") }

        // Act
        let changedPlans = try changed.map { try probe.plan($0.sql).details }
        let sharingPlans = try sharing.map { try probe.plan($0.sql).details }

        // Assert
        #expect(changedPlans.count == 1)
        #expect(changedPlans.first?.first?.hasPrefix("SEARCH s USING COVERING INDEX room_state_by_commit") == true, "\(changedPlans)")
        #expect(sharingPlans.count == 1)
        #expect(sharingPlans.first?.first?.hasPrefix("SCAN n VIRTUAL TABLE") == true, "\(sharingPlans)")
        #expect(sharingPlans.first?.dropFirst().first?.hasPrefix("SEARCH m USING COVERING INDEX room_member_by_name") == true, "\(sharingPlans)")
    }

    /// FabricSearch's statements over `sync` tables were reviewed against the current `sync` version (DC 1.3);
    /// a `sync` migration that does not bump `SearchModule.syncVersion` fails here.
    @Test func searchModuleRecordsTheCurrentSyncVersion() {
        // Arrange
        let current = SyncModule.currentVersion

        // Act
        let recorded = SearchModule.syncVersion

        // Assert
        #expect(recorded == current)
    }
}

/// The tables `scripts/large-tables.txt` lists.
enum LargeTables {
    /// The listed names, comments and blank lines removed.
    static func read() throws -> Set<String> {
        let text = try String(contentsOf: Repository.root.appending(path: "scripts/large-tables.txt"), encoding: .utf8)
        return Set(
            text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty && !$0.hasPrefix("#") })
    }
}
