package import FabricStore

/// The themes module of `ui.sqlite` (DESIGN.md 2.7.6): the themes the person brought in on this Mac, each kept as the
/// file Fabric writes for it (`ImportedTheme.json()`, the adjustments the person took included), and which one the
/// window draws with. No row chosen means Aubergine, the default. A theme paints the window every account shares, so it
/// lives in the app's own file, never an account's; losing the file costs the themes, never a behaviour.
nonisolated package enum ThemeModule: SchemaModule {
    /// `uiTheme`.
    package static let id = SchemaModuleID.uiTheme
    /// Version 1.
    package static let currentVersion = SchemaVersion.first
    /// Every build reads version 1.
    package static let minReaderBuild = BuildFloor.anyBuild
    /// Every build writes version 1.
    package static let minWriterBuild = BuildFloor.anyBuild
    /// The themes, then the one chosen.
    package static let creation: [StaticString] = [
        """
        CREATE TABLE theme (
          id    INTEGER PRIMARY KEY,
          file  TEXT    NOT NULL
        ) STRICT
        """,
        """
        CREATE TABLE theme_choice (
          id        INTEGER PRIMARY KEY CHECK (id = 1),
          theme_id  INTEGER NOT NULL
        ) STRICT
        """,
    ]
    /// No steps yet.
    package static let steps: [MigrationStep] = []
}

/// The themes module's identifier, declared with the module.
extension SchemaModuleID {
    /// The themes brought in and the one chosen, in `ui.sqlite` (DESIGN.md 2.7.6).
    nonisolated package static let uiTheme = SchemaModuleID("uiTheme")
}

/// Writes of the themes module.
nonisolated enum ThemeStatement: StoreStatement {
    /// Adds a theme under an id.
    case add
    /// Removes a theme.
    case remove
    /// Sets the one choice.
    case choose
    /// Clears the choice (Aubergine).
    case chooseBuiltIn
    /// Clears the choice when it names a theme.
    case forgetChoice

    /// The bindings of each.
    typealias Bindings = ThemeBindings

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .add: "INSERT INTO theme (id, file) VALUES (?, ?)"
        case .remove: "DELETE FROM theme WHERE id = ?"
        case .choose: "INSERT INTO theme_choice (id, theme_id) VALUES (1, ?) ON CONFLICT (id) DO UPDATE SET theme_id = excluded.theme_id"
        case .chooseBuiltIn: "DELETE FROM theme_choice"
        case .forgetChoice: "DELETE FROM theme_choice WHERE theme_id = ?"
        }
    }

    /// `uiTheme`.
    var module: SchemaModuleID { .uiTheme }
}

/// The parameters of a theme statement.
nonisolated enum ThemeBindings: SQLBindable {
    /// A theme's id and file.
    case theme(id: Int64, file: String)
    /// A theme's id.
    case id(Int64)
    /// No parameters.
    case none

    /// Binds the columns, or nothing.
    func bind(to cursor: inout BindingCursor) throws(StoreFailure) {
        switch self {
        case .theme(let id, let file):
            try id.bind(to: &cursor)
            try file.bind(to: &cursor)
        case .id(let id):
            try id.bind(to: &cursor)
        case .none:
            break
        }
    }
}

/// The themes, in the order they were brought in.
nonisolated enum ThemeListQuery: StoreQuery {
    /// Every theme.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// A theme row.
    typealias Row = ThemeRow

    /// The SQL.
    var sql: StaticString { "SELECT id, file FROM theme ORDER BY id" }
    /// `uiTheme`.
    var module: SchemaModuleID { .uiTheme }
}

/// One stored theme.
nonisolated struct ThemeRow: SQLRowDecodable, Sendable {
    /// `id`.
    let id: Int64
    /// `file`.
    let file: String

    /// Decodes `id, file`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        id = try row.int64(0)
        file = try row.text(1)
    }
}

/// Numbers of the themes module: the chosen theme's id, the next free id.
nonisolated enum ThemeNumberQuery: StoreQuery {
    /// The chosen theme's id.
    case chosen
    /// One more than the largest id.
    case nextID

    /// No parameters.
    typealias Bindings = NoBindings
    /// A number.
    typealias Row = ThemeNumber

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .chosen: "SELECT theme_id FROM theme_choice WHERE id = 1"
        case .nextID: "SELECT coalesce(max(id), 0) + 1 FROM theme"
        }
    }

    /// `uiTheme`.
    var module: SchemaModuleID { .uiTheme }
}

/// One number.
nonisolated struct ThemeNumber: SQLRowDecodable, Sendable {
    /// The number.
    let value: Int64

    /// Decodes the first column.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        value = try row.int64(0)
    }
}
