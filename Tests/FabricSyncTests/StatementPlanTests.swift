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
        let sources = try SourceStatements.shared.get()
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
        let sources = try SourceStatements.shared.get()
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
    /// `room_state_by_commit` and the read of the members sharing a look-alike key (`MemberNameInputQuery`) seeks
    /// `room_member_by_fold` once per key, with the keys as the outer loop, so neither walks the room.
    @Test func memberNameReadsSeekTheirIndexes() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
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
        let member = sharingPlans.first?.dropFirst().first
        #expect(member?.hasPrefix("SEARCH m USING") == true && member?.contains("INDEX room_member_by_fold (room_nid=? AND name_fold=?)") == true, "\(sharingPlans)")
    }

    /// Law 11 for the own-join term (DC 11.3, 11.4): every read of the user's own member events, in the term's fallback
    /// and in the adjacent and batch-start lookups, seeks `event_member_key`, and none walks the timeline sequence by its
    /// primary key to skip a sort, which read every item of the room's history in each recount.
    @Test func ownMemberReadsSeekTheOwnMemberIndex() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let own = sources.statements.filter { $0.file.contains("Unread/") && $0.sql.contains("e.type = 'm.room.member' AND e.state_key = ?2") }

        // Act
        let plans = try own.map { try probe.plan($0.sql).details }

        // Assert
        #expect(plans.count == 4, "\(plans)")
        for plan in plans {
            #expect(plan.contains { $0.hasPrefix("SEARCH e USING INDEX event_member_key (room_nid=? AND state_key=?)") }, "\(plan)")
            #expect(!plan.contains { $0.hasPrefix("SEARCH ti USING PRIMARY KEY") || $0.hasPrefix("SCAN") }, "\(plan)")
        }
    }

    /// Law 11 for a room repair's relations tail (DC 6.9): the stray delete and the reads of the room's annotated
    /// targets, thread roots and aggregated targets seek `event_relation_room` or `reaction_aggregate_room`, as do
    /// the audit's read of the room's stored aggregates and the whole-room clear, so none of them reads another
    /// room's rows.
    @Test func relationsTailStatementsSeekTheirRoomIndexes() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let relations = sources.statements.filter { $0.file.contains("Sources/FabricSync/Relations/") }
        let rebuild = relations.filter { $0.file.hasSuffix("RelationsRebuild.swift") && !$0.sql.contains("FROM event AS e JOIN") }
        let byRoom = relations.filter {
            !$0.file.hasSuffix("RelationsRebuild.swift")
                && $0.sql.contains("WHERE room_nid = ?")
                && ($0.sql.contains("FROM event_relation") || $0.sql.contains("FROM reaction_aggregate"))
        }

        // Act
        let plans = try (rebuild + byRoom).map { statement in (sql: statement.sql, details: try probe.plan(statement.sql).details) }

        // Assert
        #expect(rebuild.count == 4, "\(rebuild.map(\.sql))")
        #expect(byRoom.count == 4, "\(byRoom.map(\.sql))")
        for plan in plans {
            let first = plan.details.first ?? ""
            #expect(
                first.contains("USING COVERING INDEX event_relation_room (room_nid=?")
                    || first.contains("USING COVERING INDEX reaction_aggregate_room (room_nid=?)")
                    || first.contains("USING INDEX reaction_aggregate_room (room_nid=?)")
                    || first.contains("USING INDEX event_relation_room (room_nid=?"),
                "\(plan.sql): \(plan.details)")
            #expect(!plan.details.contains { $0.hasPrefix("SCAN") }, "\(plan.sql): \(plan.details)")
        }
    }

    /// Law 11 for an unnamed room's name (DC 10.2): each membership's heroes are read in user-ID order from
    /// `room_member_by_membership` (the co-routine of each arm is the seek alone, with no sort of its own, so it
    /// stops after five rows), only the arms' at most five rows each are sorted for the merge, and the count of
    /// the others reads the maintained `room_member_count` and the user's own row by primary key.
    @Test func heroAndMemberCountReadsAreBoundedSeeks() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let inputs = sources.statements.filter { $0.file.hasSuffix("Summaries/SummaryInputStatements.swift") }
        let heroes = inputs.filter { $0.sql.contains("UNION ALL") }
        let count = inputs.filter { $0.sql.contains("room_member_count") }

        // Act
        let heroPlans = try heroes.map { try probe.plan($0.sql).details }
        let countPlans = try count.map { try probe.plan($0.sql).details }

        // Assert
        #expect(heroPlans.count == 2)
        for details in heroPlans {
            let searches = details.indices.filter { details[$0].contains("room_member") }
            #expect(searches.count == 2, "\(details)")
            for index in searches {
                #expect(
                    details[index] == "SEARCH room_member USING COVERING INDEX room_member_by_membership (room_nid=? AND membership=?)",
                    "\(details)")
                #expect(details.dropFirst(index + 1).first?.hasPrefix("SCAN (subquery-") == true, "\(details)")
            }
            #expect(details.filter { $0.hasPrefix("SCAN") }.allSatisfy { $0.hasPrefix("SCAN (subquery-") }, "\(details)")
        }
        #expect(countPlans.count == 1)
        #expect(countPlans.first?.contains { $0.contains("SEARCH c USING INTEGER PRIMARY KEY (rowid=?)") } == true, "\(countPlans)")
        #expect(countPlans.first?.contains { $0.contains("SEARCH m USING PRIMARY KEY (room_nid=? AND user_nid=?)") } == true, "\(countPlans)")
        #expect(countPlans.first?.contains { $0.hasPrefix("SCAN") } == false, "\(countPlans)")
    }

    /// Law 11 for a compaction chunk (DC 16 "Interning", 17): whether a kept receipt, own marker or thread summary
    /// names a deleted event is one seek of `receipt_event`, `receipt_thread_root`, `receipt_outbox_event`,
    /// `receipt_outbox_thread_root` or `thread_summary_latest`, so no probe reads the room's receipts, markers or
    /// threads.
    @Test func eventReferenceProbesSeekTheirIndexes() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let purge = sources.statements.filter { $0.file.hasSuffix("Compaction/EventPurge.swift") }
        let probes = purge.filter {
            $0.sql.hasPrefix("SELECT 1 FROM receipt") || $0.sql.hasPrefix("SELECT 1 FROM thread_summary")
        }

        // Act
        let plans = try probes.map { statement in (sql: statement.sql, details: try probe.plan(statement.sql).details) }

        // Assert
        #expect(plans.count == 5, "\(probes.map(\.sql))")
        let expected = [
            "SEARCH receipt USING COVERING INDEX receipt_event (event_nid=?)",
            "SEARCH receipt USING COVERING INDEX receipt_thread_root (thread_root_nid=?)",
            "SEARCH receipt_outbox USING COVERING INDEX receipt_outbox_event (event_nid=?)",
            "SEARCH receipt_outbox USING COVERING INDEX receipt_outbox_thread_root (thread_root_nid=?)",
            "SEARCH thread_summary USING COVERING INDEX thread_summary_latest (latest_nid=?)",
        ]
        #expect(Set(plans.flatMap(\.details)) == Set(expected), "\(plans)")
        for plan in plans {
            #expect(plan.details.count == 1, "\(plan.sql): \(plan.details)")
        }
    }

    /// The rail's marks (DESIGN.md 3.5.3) read the unread rooms of the top-level spaces it is given in one statement:
    /// each space's closure is a seek on `space_closure`'s primary key and each room's main unread row a primary-key
    /// probe, so the read never scans the closures of every space and subspace (the table has no index on `room_nid`)
    /// and stays bounded by the rail's 200 spaces.
    @Test func railUnreadRoomsSeekEachTopLevelSpace() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let rail = sources.statements.filter { $0.file.hasSuffix("Shell/SpacesRailDefinition.swift") && $0.sql.contains("room_unread") }

        // Act
        let plans = try rail.map { try probe.plan($0.sql).details }

        // Assert
        #expect(plans.count == 1)
        let details = plans.first ?? []
        #expect(details.contains { $0.contains("SEARCH c USING PRIMARY KEY (space_nid=?)") }, "\(details)")
        #expect(details.contains { $0.contains("SEARCH u USING PRIMARY KEY (room_nid=? AND thread=? AND root_nid=?)") }, "\(details)")
        #expect(!details.contains { $0.contains("SCAN c") || $0.contains("SCAN u") }, "\(details)")
    }

    /// The reason of each rendered undecryptable event (EI 1.20), read on the launch path for every row of a page, seeks
    /// the event by its row id and its withheld notice by the notice's session and sender, the leading columns of its
    /// primary key, and sorts nothing in a temporary tree: the primary key orders the at most two rows by channel.
    @Test func undecryptableReasonReadSeeksTheEventAndItsNotice() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let reads = sources.statements.filter { $0.sql.contains("FROM undecryptable AS u WHERE u.event_nid = ?") }

        // Act
        let plans = try reads.map { try probe.plan($0.sql).details }

        // Assert
        #expect(plans.count == 1)
        let details = plans.first ?? []
        #expect(details.contains { $0.contains("SEARCH u USING INTEGER PRIMARY KEY (rowid=?)") }, "\(details)")
        #expect(details.contains { $0.contains("SEARCH w USING PRIMARY KEY (session_id=? AND sender_nid=?)") }, "\(details)")
        #expect(!details.contains { $0.contains("TEMP B-TREE") || $0.hasPrefix("SCAN") || $0.contains(" SCAN ") }, "\(details)")
    }

    /// The room list's read of the rooms expected encrypted runs once per page: it walks only `room_expected_encryption`,
    /// one row per room the account created or was invited to as encrypted, and finds each room's ID by primary key.
    @Test func expectedEncryptedRoomsReadWalksOnlyItsOwnTable() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let reads = sources.statements.filter { $0.file.hasSuffix("Rooms/State/ClearArrival.swift") && $0.sql.contains("room_expected_encryption") }

        // Act
        let plans = try reads.map { try probe.plan($0.sql).details }

        // Assert
        #expect(plans.count == 1)
        let details = plans.first ?? []
        #expect(details.contains { $0.contains("SCAN x") }, "\(details)")
        #expect(details.contains { $0.contains("SEARCH r USING INTEGER PRIMARY KEY (rowid=?)") }, "\(details)")
        #expect(details.count == 2, "\(details)")
    }

    /// The summary's send-queue read (DC 12.3) runs for every summarised room, so it probes `outgoing_room` and
    /// builds no temporary b-tree: a `DISTINCT` over the phases opened and freed one per room.
    @Test func sendQueueReadProbesItsRoomIndexWithoutTemporaryTree() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let outgoing = sources.statements.filter { $0.file.hasSuffix("Summaries/SummaryOutgoingStatements.swift") }
        let sendQueue = outgoing.filter { $0.sql.contains("phase IN") }

        // Act
        let plans = try sendQueue.map { try probe.plan($0.sql).details }

        // Assert
        #expect(plans.count == 1)
        let details = plans.first ?? []
        #expect(details.filter { $0.contains("SEARCH outgoing USING") && $0.contains("INDEX outgoing_room (room_nid=?)") }.count == 2, "\(details)")
        #expect(!details.contains { $0.contains("TEMP B-TREE") }, "\(details)")
        #expect(!details.contains { $0.hasPrefix("SCAN outgoing") }, "\(details)")
    }

    /// The reads the ledger's deadline timer makes after every commit (PN 1.3.5, BB CR-W11-24): the candidates waiting
    /// for decryption or context seek `notify_candidate_waiting` and the open rings `notify_ring_open`, so a commit that
    /// changes nothing reads the waiting candidates and rings, never every candidate the account has kept.
    @Test func ledgerDeadlineReadsSeekTheirIndexes() throws {
        // Arrange
        let sources = try SourceStatements.shared.get()
        let probe = try StatementPlanProbe(
            at: try TestScratch.newFolder(named: "sync").appending(path: "plans.sqlite"), creating: sources.definitions.map(\.sql))
        defer { probe.close() }
        let waiting = sources.statements.filter { $0.sql.contains("FROM notify_candidate WHERE state IN (1, 2) AND source = 1") }
        let rings = sources.statements.filter { $0.sql.contains("FROM notify_ring WHERE state IN (1, 2)") }

        // Act
        let waitingPlans = try waiting.map { try probe.plan($0.sql).details }
        let ringPlans = try rings.map { try probe.plan($0.sql).details }

        // Assert
        #expect(waitingPlans.count == 1)
        #expect(ringPlans.count == 2)
        #expect(waitingPlans.allSatisfy { $0.count == 1 && $0.first?.contains("USING INDEX notify_candidate_waiting (source=?)") == true }, "\(waitingPlans)")
        #expect(ringPlans.allSatisfy { $0.count == 1 && $0.first?.contains("USING INDEX notify_ring_open (state=?)") == true }, "\(ringPlans)")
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
