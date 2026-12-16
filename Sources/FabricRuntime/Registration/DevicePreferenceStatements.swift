internal import FabricStore

/// Device preferences, access settings and revision stamps.
enum DevicePreferenceSQL {
    /// Writes of `device_preference`.
    /// Inserts or replaces the one row.
    /// Binds the preference code.
    static let upsert: some StoreStatement<Int64> = DevicePreferenceModule.statement(
        """
        INSERT INTO device_preference (singleton, background_delivery) VALUES (1, ?)
        ON CONFLICT (singleton) DO UPDATE SET background_delivery = excluded.background_delivery
        """
    )

    /// Reads of `device_preference`.
    /// The one row's code.
    static let current: some StoreQuery<NoBindings, Int64> = DevicePreferenceModule.query(
        "SELECT background_delivery FROM device_preference WHERE singleton = 1"
    )

    /// Writes of `agent_access_preference`.
    /// Inserts or replaces the one row.
    /// Binds the preference code.
    static let upsertAccess: some StoreStatement<Int64> = DevicePreferenceModule.statement(
        """
        INSERT INTO agent_access_preference (singleton, agent_access) VALUES (1, ?)
        ON CONFLICT (singleton) DO UPDATE SET agent_access = excluded.agent_access
        """
    )

    /// Reads of `agent_access_preference`.
    /// The one row's code.
    static let currentAccess: some StoreQuery<NoBindings, Int64> = DevicePreferenceModule.query(
        "SELECT agent_access FROM agent_access_preference WHERE singleton = 1"
    )

    /// Writes of `agent_registration`.
    /// Inserts or replaces the one row.
    /// Build and path.
    static let upsertStamp: some StoreStatement<Parameters<[UInt8], String>> = DevicePreferenceModule.statement(
        """
        INSERT INTO agent_registration (singleton, build_id, app_path) VALUES (1, ?, ?)
        ON CONFLICT (singleton) DO UPDATE SET build_id = excluded.build_id, app_path = excluded.app_path
        """
    )

    /// Reads of `agent_registration`.
    /// The one row.
    static let currentStamp: some StoreQuery<NoBindings, StampRow> = DevicePreferenceModule.query(
        "SELECT build_id, app_path FROM agent_registration WHERE singleton = 1"
    )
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
