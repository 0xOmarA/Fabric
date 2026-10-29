import FabricSQLite
import Foundation

/// The logical content of one database file (docs/TESTING.md rule 5, ES 1.13.5): every table's rows in a canonical
/// order, value by value with its storage class, and what `PRAGMA integrity_check` reports.
///
/// Two files with equal digests hold the same rows, whatever their pages, free lists or write-ahead logs look like, so
/// a store left by a process killed with `SIGKILL` can be compared with one a crash world cloned at the same boundary.
/// Sealed columns are left out (their nonce differs between two writes of one value); the test compares their decoded
/// content through the store's own reader instead.
struct ParityDigest: Sendable, Equatable, CustomStringConvertible {
    /// Every table, by name.
    let tables: [ParityTable]
    /// The rows of `PRAGMA integrity_check`: `["ok"]` for a sound file.
    let integrity: [String]

    /// Reads the digest of the file at `url`, leaving out `sealed` columns. Opening it as a successor would (read and
    /// write, so a log left by a killed writer is recovered) changes no row.
    static func read(_ url: URL, leavingOut sealed: Set<ParityColumn>) throws -> ParityDigest {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let names = try strings(connection, "SELECT name FROM sqlite_schema WHERE type = 'table' ORDER BY name")
        let tables = try names.map { name in
            let columns = try strings(connection, "SELECT name FROM pragma_table_info('\(name)') ORDER BY cid")
                .filter { !sealed.contains(ParityColumn(table: name, column: $0)) }
            return ParityTable(name: name, columns: columns, rows: try rows(connection, table: name, columns: columns))
        }
        return ParityDigest(tables: tables, integrity: try strings(connection, "PRAGMA integrity_check"))
    }

    /// The number of rows of `table`, or `nil` when the file has no such table.
    func rowCount(of table: String) -> Int? {
        tables.first { $0.name == table }?.rows.count
    }

    /// Every table with its rows, one per line.
    var description: String {
        (tables.map(\.description) + ["integrity: \(integrity)"]).joined(separator: "\n")
    }

    /// The single text column of every row `sql` returns.
    private static func strings(_ connection: SQLiteConnection, _ sql: String) throws -> [String] {
        let statement = try connection.prepareUncached(sql)
        var values: [String] = []
        while try statement.step() == .row {
            guard case .text(let value) = statement.column(at: 0) else {
                throw ParityFailure.unreadableDigest("\(sql): a row is not text")
            }
            values.append(value)
        }
        return values
    }

    /// Every row of `table`'s `columns`, ordered by every column in turn, each rendered with its storage class.
    private static func rows(_ connection: SQLiteConnection, table: String, columns: [String]) throws -> [String] {
        guard !columns.isEmpty else {
            return []
        }
        let list = columns.map { "\"\($0)\"" }.joined(separator: ", ")
        let order = (1...columns.count).map(String.init).joined(separator: ", ")
        let statement = try connection.prepareUncached("SELECT \(list) FROM \"\(table)\" ORDER BY \(order)")
        var rows: [String] = []
        while try statement.step() == .row {
            rows.append((0..<Int32(columns.count)).map { rendered(statement.column(at: $0)) }.joined(separator: " | "))
        }
        return rows
    }

    /// One byte as two lowercase hex digits.
    private static func hex(_ byte: UInt8) -> String {
        let digits = String(byte, radix: 16)
        return digits.count == 1 ? "0" + digits : digits
    }

    /// One value with its storage class, so `1` and `'1'` differ.
    private static func rendered(_ value: SQLiteValue) -> String {
        switch value {
        case .integer(let integer): "i\(integer)"
        case .real(let real): "r\(real)"
        case .text(let text): "t'\(text)'"
        case .blob(let bytes): "x'\(bytes.map(hex).joined())'"
        case .null: "null"
        }
    }
}

/// One table of a digest.
struct ParityTable: Sendable, Equatable, CustomStringConvertible {
    /// The table's name.
    let name: String
    /// The columns read, in declaration order.
    let columns: [String]
    /// The rows, in canonical order.
    let rows: [String]

    /// `name(columns): rows`.
    var description: String {
        "\(name)(\(columns.joined(separator: ", "))): \(rows)"
    }
}
