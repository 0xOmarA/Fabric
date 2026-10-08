internal import FabricCore
package import FabricStore

/// The selection module of `ui.sqlite` (ES 1.8.14): the room the window showed last, so the first frame of the next
/// launch can show it again (ES 1.9 step 3).
///
/// One row at most: a missing row means no room was selected, so the launch shows the room list alone. Like every
/// non-fenced database the file evolves additively (backbone 3.8); losing it costs only the selection, never a
/// behaviour (attack R1-IC-15).
nonisolated package enum SelectionModule: SchemaModule {
    /// `uiSelection`.
    package static let id = SchemaModuleID.uiSelection
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The table of ES 1.8.14.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE selection (
          id       INTEGER PRIMARY KEY CHECK (id = 1),
          account  BLOB    NOT NULL,
          room_id  TEXT    NOT NULL
        ) STRICT
        """
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The selection module's identifier, declared with the module.
extension SchemaModuleID {
    /// The window's last selection in `ui.sqlite` (ES 1.8.14).
    nonisolated package static let uiSelection = SchemaModuleID("uiSelection")
}

/// Writes of `selection`.
nonisolated enum SelectionStatement: StoreStatement {
    /// Sets the one row.
    case set
    /// Deletes it.
    case clear

    /// The account's bytes and the room for `set`; none for `clear`.
    typealias Bindings = SelectionBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .set:
            "INSERT INTO selection (id, account, room_id) VALUES (1, ?, ?) ON CONFLICT (id) DO UPDATE SET account = excluded.account, room_id = excluded.room_id"
        case .clear: "DELETE FROM selection"
        }
    }

    /// `uiSelection`.
    var module: SchemaModuleID { .uiSelection }
}

/// Reads of `selection`.
nonisolated enum SelectionQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = SelectionRow

    /// The SQL.
    var sql: StaticString { "SELECT account, room_id FROM selection WHERE id = 1" }
    /// `uiSelection`.
    var module: SchemaModuleID { .uiSelection }
}

/// The parameters of a selection statement.
nonisolated enum SelectionBindings: SQLBindable {
    /// The account's key bytes and the room.
    case row(account: [UInt8], room: String)
    /// No parameters.
    case none

    /// Binds the row's columns, or nothing.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .row(let account, let room):
            try account.bind(to: &cursor)
            try room.bind(to: &cursor)
        case .none:
            break
        }
    }
}

/// The stored selection row.
nonisolated struct SelectionRow: SQLRowDecodable, Sendable {
    /// `account`: the account key's bytes.
    let account: [UInt8]
    /// `room_id`.
    let room: String

    /// Decodes `account, room_id`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        account = try row.blob(0)
        room = try row.text(1)
    }
}
