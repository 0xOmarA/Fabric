internal import FabricStore

/// Writes of `device_preference`.
enum PreferenceStatement: StoreStatement {
    /// Inserts or replaces the one row.
    case upsert

    /// The preference code.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO device_preference (singleton, background_delivery) VALUES (1, ?)
        ON CONFLICT (singleton) DO UPDATE SET background_delivery = excluded.background_delivery
        """
    }
    /// `device_preference`.
    var module: SchemaModuleID { .devicePreference }
}

/// Reads of `device_preference`.
enum PreferenceQuery: StoreQuery {
    /// The one row's code.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT background_delivery FROM device_preference WHERE singleton = 1" }
    /// `device_preference`.
    var module: SchemaModuleID { .devicePreference }
}

/// Writes of `agent_access_preference`.
enum AccessPreferenceStatement: StoreStatement {
    /// Inserts or replaces the one row.
    case upsert

    /// The preference code.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO agent_access_preference (singleton, agent_access) VALUES (1, ?)
        ON CONFLICT (singleton) DO UPDATE SET agent_access = excluded.agent_access
        """
    }
    /// `device_preference`.
    var module: SchemaModuleID { .devicePreference }
}

/// Reads of `agent_access_preference`.
enum AccessPreferenceQuery: StoreQuery {
    /// The one row's code.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The code.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT agent_access FROM agent_access_preference WHERE singleton = 1" }
    /// `device_preference`.
    var module: SchemaModuleID { .devicePreference }
}

/// Writes of `agent_registration`.
enum StampStatement: StoreStatement {
    /// Inserts or replaces the one row.
    case upsert

    /// Build and path.
    typealias Bindings = Parameters<[UInt8], String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO agent_registration (singleton, build_id, app_path) VALUES (1, ?, ?)
        ON CONFLICT (singleton) DO UPDATE SET build_id = excluded.build_id, app_path = excluded.app_path
        """
    }
    /// `device_preference`.
    var module: SchemaModuleID { .devicePreference }
}

/// Reads of `agent_registration`.
enum StampQuery: StoreQuery {
    /// The one row.
    case current

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row.
    typealias Row = StampRow

    /// The SQL.
    var sql: StaticString { "SELECT build_id, app_path FROM agent_registration WHERE singleton = 1" }
    /// `device_preference`.
    var module: SchemaModuleID { .devicePreference }
}

/// One `agent_registration` row.
struct StampRow: Sendable, SQLRowDecodable {
    /// The build's bytes.
    let build: [UInt8]
    /// The bundle path.
    let path: String

    /// Decodes `build_id, app_path`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        build = try row.blob(0)
        path = try row.text(1)
    }
}
