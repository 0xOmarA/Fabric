package import FabricCore
internal import FabricStore

/// The wall-clock instant from which an intent's connectivity bound runs (`intent_bound`, work schema version 4;
/// `IntentKind.connectivityBound`, DESIGN 3.12.3), in Unix milliseconds on the `IntentWallClock`, when the intent was
/// created or when the person last chose Send Now on it once it was held.
///
/// | Row | Meaning | Written |
/// |-----|---------|---------|
/// | none | the intent has no bound, ended, or was created by a build or a creator that wrote none | deleted when the intent succeeds, fails or is deleted |
/// | `since_ms` | the bound runs from this instant | by `IntentCreator` from `IntentWallTime.now`, by Send Now (`IntentControl.reopen`), and by the engine the first time it looks at a bounded intent with no row |
///
/// The engine holds a bounded intent that waits for a connection once its `IntentWallClock` reads `since + bound`,
/// whatever happened between (a sleep, a relaunch), since the person's wait is wall-clock time. Instants are on the
/// homeserver's scale (`ServerInstant`, Law 14).
enum IntentBound {
    /// The instant the bound of `id` runs from, `nil` when it has no row.
    static func since(of id: IntentID, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> ServerInstant? {
        try snapshot.query(IntentBoundQuery.byID, id.bytes).first.map(ServerInstant.init(milliseconds:))
    }

    /// The instant the bound of `id` runs from, `nil` when it has no row.
    static func since(of id: IntentID, in txn: borrowing WriteTransaction) throws(StoreFailure) -> ServerInstant? {
        try txn.query(IntentBoundQuery.byID, id.bytes).first.map(ServerInstant.init(milliseconds:))
    }

    /// Starts the bound of `id` at `instant`.
    static func set(_ instant: ServerInstant, for id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IntentBoundStatement.upsert, Parameters(id.bytes, instant.milliseconds), effect: .bookkeeping)
    }

    /// Deletes the row of `id`.
    static func forget(_ id: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(IntentBoundDeleteStatement.byID, id.bytes, effect: .bookkeeping)
    }
}

/// What happens to a bounded intent still unsent when its bound passed (`IntentKind.connectivityBound`).
package enum ConnectivityBound: Sendable, Hashable {
    /// The person's act: held for them (`ParkReason.noConnection`) once it waited this long, on the wall clock from the
    /// act, while no connection was known to work; an intent whose hour passed while the connection worked (it waited
    /// behind a held one, a slow server) goes in order instead.
    case hold(after: Duration)
    /// A notice that means nothing late (typing): dropped once it is this old, whatever the connection, and dropped too
    /// when it was made before this engine started (across a quit or a crash), so it is never sent late.
    case drop(after: Duration)

    /// How long the intent may wait.
    package var length: Duration {
        switch self {
        case .hold(let length), .drop(let length): length
        }
    }
}

/// The connectivity bounds of the kinds that have one.
package enum ConnectivityBounds {
    /// What the person sends into a room (messages, reactions, edits, deletions): held after an hour without a
    /// connection, so nothing they wrote goes out hours later without them asking again (DESIGN 3.12.3, owner's lead
    /// 2026-11-14).
    package static let personsAct = ConnectivityBound.hold(after: .seconds(3_600))
    /// A typing notice: dropped once it is five seconds old (the composer's own stop follows the last keystroke after five
    /// seconds, and the server shows a typer for ten), and never kept across a quit or a crash.
    package static let typing = ConnectivityBound.drop(after: .seconds(5))
}

/// The clock a connectivity bound is read on (`IntentBound`): the homeserver's clock as this process estimates it, with
/// this Mac's clock standing in while no answer gave a readable `Date` (Law 14, as `MacClock`). Both count sleep, so a
/// Mac that slept through the bound wakes past it.
///
/// ```swift
/// let clock = IntentWallClock { estimate.now.known ?? time.mac.now() }
/// ```
package struct IntentWallClock: Sendable {
    /// Produces the current reading.
    private let read: @Sendable () -> ServerInstant

    /// A clock reading `read`.
    package init(reading read: @escaping @Sendable () -> ServerInstant) {
        self.read = read
    }

    /// This Mac's clock of `time`, for a process that knows no homeserver clock (tests, tools).
    package static func mac(of time: TimeSource) -> IntentWallClock {
        IntentWallClock { time.mac.now() }
    }

    /// The current reading.
    package func now() -> ServerInstant {
        read()
    }
}

/// The bound clock's reading where intents are created or reopened for the person: the command importer sets it around each
/// command it imports, so `IntentCreator` and `IntentControl.reopen` start a bound at the person's own moment without a
/// clock in every creator. Unset elsewhere; the engine then starts the bound when it first looks.
///
/// ```swift
/// try IntentWallTime.$now.withValue(wallClock.now()) { try handler.handle(...) }
/// ```
package enum IntentWallTime {
    /// The wall clock of the current import, `nil` outside one.
    @TaskLocal package static var now: ServerInstant?
}

/// Reads `intent_bound`.
enum IntentBoundQuery: StoreQuery {
    /// The instant of one intent's row.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]
    /// Unix milliseconds.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT since_ms FROM intent_bound WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Writes one row of `intent_bound`.
enum IntentBoundStatement: StoreStatement {
    /// Inserts or replaces one intent's row.
    case upsert

    /// The intent ID and the instant.
    typealias Bindings = Parameters<[UInt8], Int64>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO intent_bound (intent_id, since_ms) VALUES (?, ?) ON CONFLICT (intent_id) DO UPDATE SET since_ms = excluded.since_ms"
    }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}

/// Deletes one row of `intent_bound`.
enum IntentBoundDeleteStatement: StoreStatement {
    /// Deletes one intent's row.
    case byID

    /// The intent ID.
    typealias Bindings = [UInt8]

    /// The SQL.
    var sql: StaticString { "DELETE FROM intent_bound WHERE intent_id = ?" }
    /// The work module.
    var module: SchemaModuleID { WorkModule.id }
}
