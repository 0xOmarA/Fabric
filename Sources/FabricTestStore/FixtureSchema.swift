internal import FabricSQLite
package import Foundation

/// One row of `sqlite_schema`, without its root page.
package struct SchemaObject: Sendable, Hashable, CustomStringConvertible {
    /// `table`, `index`, `trigger` or `view`.
    package let type: String
    /// The object's name.
    let name: String
    /// The table it belongs to.
    let table: String
    /// Its normalised DDL; absent for the indexes SQLite creates for `UNIQUE` and `PRIMARY KEY` constraints.
    package let ddl: String?

    /// `<type> <name>`.
    package var description: String { "\(type) \(name)" }
}

/// Plain reads of a database file's schema and catalog.
package enum SchemaObjects {
    /// Every object of the file at `url`, by name.
    package static func read(_ url: URL) throws -> [String: SchemaObject] {
        let connection = try SQLiteConnection(path: url.path(percentEncoded: false), mode: .existingOnly)
        defer { connection.close() }
        let statement = try connection.prepareUncached("SELECT type, name, tbl_name, sql FROM sqlite_schema")
        var objects: [String: SchemaObject] = [:]
        while try statement.step() == .row {
            guard case .text(let type) = statement.column(at: 0), case .text(let name) = statement.column(at: 1),
                case .text(let table) = statement.column(at: 2)
            else {
                throw SchemaObjectsError.malformedRow(url.lastPathComponent)
            }
            let ddl: String? =
                switch statement.column(at: 3) {
                case .text(let sql): DDLText.normalised(sql)
                case .null: nil
                case .integer, .real, .blob: throw SchemaObjectsError.malformedRow(url.lastPathComponent)
                }
            objects[name] = SchemaObject(type: type, name: name, table: table, ddl: ddl)
        }
        return objects
    }
}

/// Why a schema could not be read.
enum SchemaObjectsError: Error {
    /// A `sqlite_schema` or `schema_module` row of the named file has an unexpected column type.
    case malformedRow(String)
}

/// DDL text compared by meaning rather than layout.
package enum DDLText {
    /// `sql` without `--` comments and with whitespace collapsed, so reflowing a module's DDL or rewording
    /// its comments is not drift; a `--` inside a quoted literal or identifier is kept.
    package static func normalised(_ sql: String) -> String {
        sql.split(separator: "\n", omittingEmptySubsequences: false).map(withoutComment).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .replacing("( ", with: "(").replacing(" )", with: ")").replacing(" ,", with: ",")
    }

    /// One line up to its `--` comment.
    private static func withoutComment(_ line: Substring) -> Substring {
        var quote: Character?
        var previous: Character?
        for (index, character) in zip(line.indices, line) {
            switch (quote, character) {
            case (.none, "'"), (.none, "\""):
                quote = character
            case (.some(let open), _) where open == character:
                quote = nil
            case (.none, "-") where previous == "-":
                return line[..<line.index(before: index)]
            case (.none, _), (.some, _):
                break
            }
            previous = character
        }
        return line
    }
}
