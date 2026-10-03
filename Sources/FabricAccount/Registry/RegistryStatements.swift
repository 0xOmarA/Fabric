internal import FabricStore

/// Every row of the registry's `account` table in display order.
enum RegistryAllQuery: StoreQuery {
    /// The rows.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// The decoded row.
    typealias Row = AccountRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal
        FROM account ORDER BY ordinal, account_key
        """
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// One row of the registry's `account` table.
enum RegistryRowQuery: StoreQuery {
    /// The row of one key.
    case byKey

    /// The account key.
    typealias Bindings = String
    /// The decoded row.
    typealias Row = AccountRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal
        FROM account WHERE account_key = ?
        """
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Inserts a new account row.
enum RegistryInsertStatement: StoreStatement {
    /// The row at sequence 0, last in display order.
    case insert

    /// Key, user, device, homeserver, stage code, stage payload.
    typealias Bindings = Parameters<String, String, String, String, Int64, [UInt8]?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account (account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal)
        SELECT ?, ?, ?, ?, ?, ?, 0, coalesce(max(ordinal), 0) + 1 FROM account
        """
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// The compare-and-set transition of EI 1.8.
enum RegistryTransitionStatement: StoreStatement {
    /// New stage and payload, `stage_seq + 1`, only at the expected sequence.
    case transition

    /// Stage code, stage payload, key, expected sequence.
    typealias Bindings = Parameters<Int64, [UInt8]?, String, Int64>

    /// The SQL.
    var sql: StaticString {
        "UPDATE account SET stage = ?, stage_detail = ?, stage_seq = stage_seq + 1 WHERE account_key = ? AND stage_seq = ?"
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Removes a row at the expected sequence.
enum RegistryRemoveStatement: StoreStatement {
    /// The delete.
    case remove

    /// Key, expected sequence.
    typealias Bindings = Parameters<String, Int64>

    /// The SQL.
    var sql: StaticString { "DELETE FROM account WHERE account_key = ? AND stage_seq = ?" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}
