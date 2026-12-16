/// SQL for one schema module. The module identifies the owner when a bind or row decode fails.
///
/// Writes go through `WriteTransaction.execute` with a `StatementEffect`. Add `StoreQuery` for reads
/// and `HotStatement` for work whose query plan must stay bounded as the store grows (DC 2.2).
///
/// ```swift
/// enum CountRooms: StoreQuery, SyncStatement {
///     case all
///     typealias Bindings = NoBindings
///     typealias Row = Int64
///     var sql: StaticString { "SELECT COUNT(*) FROM room_list_entry" }
/// }
/// ```
package protocol StoreStatement: Sendable, Hashable {
    /// Parameters, bound by position in declaration order.
    associatedtype Bindings: SQLBindable
    /// The SQL text, a compile-time constant holding exactly one statement.
    var sql: StaticString { get }
    /// The schema module that owns the tables this statement touches.
    var module: SchemaModuleID { get }
}

/// Statements with one fixed owner use its schema identifier for every case.
package protocol ModuleStatement: StoreStatement {
    /// The module responsible for this statement.
    associatedtype Owner: SchemaModule
}

extension ModuleStatement {
    /// Use the identifier registered for migrations and corruption reports.
    package var module: SchemaModuleID { Owner.id }
}

/// A statement run per event, batch or frame. Its plan must not scan a large table (DC 2.2).
package protocol HotStatement: StoreStatement {}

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
