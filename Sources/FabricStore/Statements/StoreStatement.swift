/// A statement of one schema module, prepared once per connection and cached by its SQL (DC 2.2).
///
/// Modules declare their statements as cases of an enum, so there is no runtime SQL string construction and
/// every statement can be prepared against a freshly migrated store by a plan test (lint L11). Writes go
/// through `WriteTransaction.execute`, which demands a `StatementEffect`; reads through `query`.
///
/// ```swift
/// enum NoteStatement: StoreStatement {
///     case insert
///     typealias Bindings = Parameters<Int64, String>
///     var sql: StaticString { "INSERT INTO note (room, body) VALUES (?, ?)" }
///     var module: SchemaModuleID { .init("notes") }
/// }
/// ```
package protocol StoreStatement: Sendable, Hashable {
    /// Parameters, bound by position in declaration order.
    associatedtype Bindings: SQLBindable
    /// The SQL text, a compile-time constant holding exactly one statement.
    var sql: StaticString { get }
    /// The schema module that owns the tables this statement touches.
    var module: SchemaModuleID { get }
    /// Whether the statement runs on a hot path, where a plan test refuses full scans of large tables (DC 2.2).
    var heat: StatementHeat { get }
}

extension StoreStatement {
    /// Statements are ordinary unless they declare otherwise.
    package var heat: StatementHeat { .ordinary }
}

/// A statement that returns rows of one decoded type.
package protocol StoreQuery: StoreStatement {
    /// The decoded row.
    associatedtype Row: SQLRowDecodable & Sendable
}

/// Values that bind to statement parameters without going through strings.
package protocol SQLBindable: Sendable {
    /// Binds `self` at the cursor's next parameter index and advances it.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure)
}

/// Rows decoded column by column; an unknown persisted enum code is `corruptRow`, never a default (DC 2.2).
package protocol SQLRowDecodable {
    /// Decodes the current row.
    init(row: borrowing RowCursor) throws(StoreFailure)
}

/// An enum persisted as an integer code; decoding an unknown code throws `corruptRow` (DC 2.2).
package protocol PersistedCode: RawRepresentable, SQLBindable where RawValue == Int64 {}

extension PersistedCode {
    /// Binds the code.
    package func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        try cursor.bind(rawValue)
    }
}

/// How hot a statement is (DC 2.2, lint L11).
package enum StatementHeat: Sendable, Hashable {
    /// Runs per frame, per event or per batch: its plan must not scan a large table.
    case hot
    /// Any other statement.
    case ordinary
}
