package import FabricSQLite
package import Foundation

/// A scratch database with every schema module's tables, on a connection opened exactly as production opens
/// them, for `StatementPlanTests` (DC 2.2, lint L11).
///
/// The connection comes from the same opener as every store connection, so double-quoted string literals are
/// errors (`SQLITE_DBCONFIG_DQS_DML`, `_DQS_DDL` off) and defensive mode is on (C7, F7, D15): a statement that
/// prepares here prepares in production. `plan(_:)` runs `EXPLAIN QUERY PLAN` and resolves table aliases, so a
/// full scan written as `FROM event AS e` is still reported as a scan of `event`.
///
/// ```swift
/// let probe = try StatementPlanProbe(at: scratch, creating: moduleDDL)
/// #expect(probe.prepare("SELECT event_nid FROM event WHERE room_nid = ?") == .prepared)
/// #expect(try probe.plan("SELECT count(*) FROM event").scannedTables == ["event"])
/// ```
package struct StatementPlanProbe {
    /// The scratch connection.
    private let connection: SQLiteConnection

    /// Creates the database at `url` with the schema catalog and `ddl`; table creation runs before indexes, so
    /// the order of modules does not matter. A migration step that rebuilds a table (drops it and creates it again in the
    /// text its module's creation also holds) leaves one table: the same creation text runs once, and a `DROP TABLE` of a
    /// table some statement creates is not run.
    ///
    /// The connection carries the FTS5 bridge (`registerFabricText`), so the search file's `search_text` over the
    /// tokenizer `fabric` is created like any table, and the file is attached to itself as `search`, so statements
    /// that name the attached search file (`search.search_meta`, `PRAGMA search.wal_checkpoint`) prepare against the
    /// same tables (search engine options 4.3), with the reader's vocabulary table over it (`temp.search_vocab`).
    ///
    /// The statements run in one transaction, so building the probe commits once: the connection is a power-safe
    /// writer, on which every autocommitted statement would be a full sync of the log (about two hundred for the
    /// whole schema). A failing statement rolls the transaction back.
    package init(at url: URL, creating ddl: [String]) throws(StatementPlanError) {
        do {
            connection = try ConnectionOpener(kind: .accountStore, profile: .host)
                .open(url, as: .writer(.scratch, creation: .createIfMissing))
        } catch {
            throw .open(error)
        }
        do {
            try connection.registerFabricText()
        } catch {
            connection.close()
            throw .schema(statement: "registerFabricText", failure: error)
        }
        let ordered = Self.ordered(ddl)
        do {
            try Self.run(["BEGIN IMMEDIATE", SchemaCatalog.creation] + ordered + ["COMMIT"], on: connection)
            let path = url.path(percentEncoded: false).split(separator: "'", omittingEmptySubsequences: false)
                .joined(separator: "''")
            try Self.run(["ATTACH DATABASE '\(path)' AS search", SearchFileAttachment.vocabularyCreation], on: connection)
        } catch {
            try? connection.execute("ROLLBACK")
            connection.close()
            throw error
        }
    }

    /// Runs `statements` in order on `connection`, naming the first that fails.
    private static func run(_ statements: [String], on connection: SQLiteConnection) throws(StatementPlanError) {
        for statement in statements {
            do {
                try connection.execute(statement)
            } catch {
                throw .schema(statement: statement, failure: error)
            }
        }
    }

    /// The safety switches the connection runs with.
    package func safety() throws(StatementPlanError) -> ConnectionSafety {
        do {
            return ConnectionSafety(
                doubleQuotedStringsInDML: try connection.state(of: .doubleQuotedStringsInDML),
                doubleQuotedStringsInDDL: try connection.state(of: .doubleQuotedStringsInDDL),
                defensive: try connection.state(of: .defensive))
        } catch {
            throw .safety(error)
        }
    }

    /// Prepares `sql` without running it.
    package func prepare(_ sql: String) -> StatementPreparation {
        do {
            _ = try connection.prepareUncached(sql)
            return .prepared
        } catch {
            return .refused(String(describing: error))
        }
    }

    /// The query plan of `sql`, with the tables it scans in full.
    package func plan(_ sql: String) throws(StatementPlanError) -> QueryPlan {
        let details: [String]
        do {
            let statement = try connection.prepareUncached("EXPLAIN QUERY PLAN " + sql)
            details = try Self.planDetails(of: statement)
        } catch {
            throw .plan(sql: sql, failure: error)
        }
        let aliases = TableAliases(sql: sql)
        let scanned = details.compactMap { detail -> String? in
            let words = detail.split(separator: " ")
            guard let verb = words.first, verb == "SCAN", words.count >= 2 else {
                return nil
            }
            return aliases.table(named: String(words[1]))
        }
        return QueryPlan(details: details, scannedTables: Set(scanned))
    }

    /// Closes the scratch connection.
    package func close() {
        connection.close()
    }

    /// `ddl` in the order the probe runs it: each table creation once, then everything else but the drops of a table a
    /// creation makes.
    private static func ordered(_ ddl: [String]) -> [String] {
        var seen: Set<String> = []
        let creations = ddl.filter(createsTable).filter { seen.insert($0.trimmingCharacters(in: .whitespacesAndNewlines)).inserted }
        let created = Set(creations.compactMap { table(named: $0, after: ["CREATE", "TABLE"]) })
        let rest = ddl.filter { statement in
            guard !createsTable(statement) else {
                return false
            }
            guard let dropped = table(named: statement, after: ["DROP", "TABLE"]) else {
                return true
            }
            return !created.contains(dropped)
        }
        return creations + rest
    }

    /// The table `statement` names after `introducer` (and an `IF [NOT] EXISTS`), lowercased; nil when it does not start
    /// with `introducer`.
    private static func table(named statement: String, after introducer: [String]) -> String? {
        var words = statement.split(whereSeparator: \.isWhitespace).map { $0.uppercased() }
        guard words.starts(with: introducer) else {
            return nil
        }
        words.removeFirst(introducer.count)
        for skipped in [["IF", "NOT", "EXISTS"], ["IF", "EXISTS"]] where words.starts(with: skipped) {
            words.removeFirst(skipped.count)
        }
        return words.first.map { $0.lowercased().split(separator: "(").first.map(String.init) ?? $0.lowercased() }
    }

    /// Whether a DDL statement creates a table (ordinary or virtual).
    private static func createsTable(_ statement: String) -> Bool {
        let words = statement.split(whereSeparator: \.isWhitespace).prefix(3).map { $0.uppercased() }
        return words.starts(with: ["CREATE", "TABLE"]) || words.starts(with: ["CREATE", "VIRTUAL", "TABLE"])
    }

    /// The `detail` column of every plan row.
    private static func planDetails(of statement: SQLiteStatement) throws(SQLiteFailure) -> [String] {
        var details: [String] = []
        while try statement.step() == .row {
            if case .text(let detail) = statement.column(at: 3) {
                details.append(detail)
            }
        }
        return details
    }
}

/// The safety switches of a connection (DC 2.1).
package struct ConnectionSafety: Sendable, Equatable {
    /// `SQLITE_DBCONFIG_DQS_DML`.
    package let doubleQuotedStringsInDML: SQLiteSwitch
    /// `SQLITE_DBCONFIG_DQS_DDL`.
    package let doubleQuotedStringsInDDL: SQLiteSwitch
    /// `SQLITE_DBCONFIG_DEFENSIVE`.
    package let defensive: SQLiteSwitch
}

/// Whether SQLite accepted a statement.
package enum StatementPreparation: Sendable, Equatable {
    /// It prepared.
    case prepared
    /// SQLite refused it with this message.
    case refused(String)
}

/// The plan SQLite chose for a statement.
package struct QueryPlan: Sendable, Equatable {
    /// Every `EXPLAIN QUERY PLAN` detail line, in order.
    package let details: [String]
    /// The tables a `SCAN` line reads in full, aliases resolved to table names.
    package let scannedTables: Set<String>
}

/// Table aliases of one statement, read from its `FROM`, `JOIN`, `UPDATE` and `INTO` clauses.
///
/// `EXPLAIN QUERY PLAN` names an aliased table by its alias (`SCAN e`), so the plan check maps names back to
/// tables before comparing them with `scripts/large-tables.txt`.
private struct TableAliases {
    /// Alias to table.
    private let tables: [String: String]

    /// Reads the aliases of `sql`.
    init(sql: String) {
        let tokens = Self.tokens(of: sql)
        tables = tokens.indices.filter { Self.introducers.contains(tokens[$0].uppercased()) }
            .reduce(into: [:]) { tables, introducer in
                tables.merge(Self.aliases(in: tokens[(introducer + 1)...])) { _, later in later }
            }
    }

    /// The table `name` stands for: itself unless it is an alias.
    func table(named name: String) -> String {
        tables[name] ?? name
    }

    /// Identifier words and commas, in order; every other character separates tokens.
    private static func tokens(of sql: String) -> [String] {
        sql.split(whereSeparator: { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == ",") })
            .flatMap { word in
                word.split(separator: ",", omittingEmptySubsequences: false).map(String.init)
                    .flatMap { [$0, ","] }.dropLast()
            }
            .filter { !$0.isEmpty }
    }

    /// The aliases of the comma-separated table list that starts `tokens`: `table [AS] alias, ...`.
    private static func aliases(in tokens: ArraySlice<String>) -> [String: String] {
        guard let table = tokens.first, table != "," else {
            return [:]
        }
        let afterTable = tokens.dropFirst()
        let aliasStart = afterTable.first?.uppercased() == "AS" ? afterTable.dropFirst() : afterTable
        let named = aliasStart.first.flatMap { candidate in
            candidate == "," || keywords.contains(candidate.uppercased()) ? nil : candidate
        }
        let rest = named.map { _ in aliasStart.dropFirst() } ?? aliasStart
        let own = named.map { [$0: table] } ?? [:]
        guard rest.first == "," else {
            return own
        }
        return own.merging(aliases(in: rest.dropFirst())) { _, later in later }
    }

    /// Words a table name follows.
    private static let introducers: Set<String> = ["FROM", "JOIN", "UPDATE", "INTO"]
    /// Words that follow a table name without being an alias.
    private static let keywords: Set<String> = [
        "WHERE", "JOIN", "LEFT", "INNER", "CROSS", "OUTER", "NATURAL", "ON", "USING", "ORDER", "GROUP", "LIMIT",
        "SET", "VALUES", "SELECT", "DEFAULT", "RETURNING", "HAVING", "UNION", "EXCEPT", "INTERSECT", "WINDOW",
        "INDEXED", "NOT", "AS",
    ]
}

/// Why the probe could not be built or a plan could not be read.
package enum StatementPlanError: Error, Sendable {
    /// The scratch database could not be opened.
    case open(StoreFailure)
    /// A module's DDL failed.
    case schema(statement: String, failure: SQLiteFailure)
    /// The connection's switches could not be read.
    case safety(SQLiteFailure)
    /// `EXPLAIN QUERY PLAN` failed.
    case plan(sql: String, failure: SQLiteFailure)
}
