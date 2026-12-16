/// SQL for one schema module. The module identifies the owner when a bind or row decode fails.
///
/// Write with `WriteTransaction.execute` and a `StatementEffect`. A query also declares the row decoder.
/// Use `hotQuery` or `hotStatement` for work whose plan must stay bounded as the store grows (DC 2.2).
///
/// ```swift
/// enum CountRooms {
///     static let all: some StoreQuery<NoBindings, Int64> = SyncModule.query("SELECT COUNT(*) FROM room_list_entry")
/// }
/// ```
///
/// An enum that selects between multiple SQL literals can conform to the protocols directly.
package protocol StoreStatement<Bindings>: Sendable, Hashable {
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
package protocol HotStatement<Bindings>: StoreStatement {}

/// A statement that returns rows of one decoded type.
package protocol StoreQuery<Bindings, Row>: StoreStatement {
    /// The decoded row.
    associatedtype Row: SQLRowDecodable & Sendable
}

/// A query that must keep its work bounded even on a large store.
package protocol HotQuery<Bindings, Row>: StoreQuery, HotStatement {}

extension SchemaModule {
    /// A single statement with typed positional parameters, owned by this module.
    package static func statement<B: SQLBindable>(_ sql: StaticString) -> some StoreStatement<B> {
        FixedSQL<Self, B, Void, Ordinary>(sql: sql)
    }

    /// A single statement whose plan must stay bounded.
    package static func hotStatement<B: SQLBindable>(_ sql: StaticString) -> some HotStatement<B> {
        FixedSQL<Self, B, Void, Hot>(sql: sql)
    }

    /// A single query with typed positional parameters and a row decoder.
    package static func query<B: SQLBindable, R: SQLRowDecodable & Sendable>(_ sql: StaticString) -> some StoreQuery<B, R> {
        FixedSQL<Self, B, R, Ordinary>(sql: sql)
    }

    /// A single query whose plan must stay bounded.
    package static func hotQuery<B: SQLBindable, R: SQLRowDecodable & Sendable>(_ sql: StaticString) -> some HotQuery<B, R> {
        FixedSQL<Self, B, R, Hot>(sql: sql)
    }
}

/// No additional plan constraints.
private enum Ordinary {}
/// Marks a bounded plan without storing a per-statement flag.
private enum Hot {}

/// The module, bindings, result and plan are fixed at declaration. Only the literal travels
/// to the runner. Each opaque declaration has its own type, even with identical parameters.
private struct FixedSQL<Owner: SchemaModule, Bindings: SQLBindable, Result: Sendable, Plan>: ModuleStatement {
    /// The single SQL literal for this declaration.
    let sql: StaticString

    /// Compare the exact bytes SQLite sees, independent of literal storage.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.sql.description.utf8.elementsEqual(rhs.sql.description.utf8)
    }

    /// Hash the SQL text.
    func hash(into hasher: inout Hasher) {
        hasher.combine(sql.description)
    }
}

extension FixedSQL: StoreQuery where Result: SQLRowDecodable {
    /// The decoder supplied at the call site.
    typealias Row = Result
}

extension FixedSQL: HotStatement where Plan == Hot {}
extension FixedSQL: HotQuery where Result: SQLRowDecodable, Plan == Hot {}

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
