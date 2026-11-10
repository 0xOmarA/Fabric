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
        SELECT account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal, access, replaces, sign_in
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
        SELECT account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal, access, replaces, sign_in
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

    /// Key, user, device, homeserver, stage code, stage payload, access code, replaced guest, sign-in method code.
    typealias Bindings = Parameters<String, String, String, String, Int64, [UInt8]?, Int64, String?, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account (account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal, access, replaces, sign_in)
        SELECT ?, ?, ?, ?, ?, ?, 0, coalesce(max(ordinal), 0) + 1, ?, ?, ? FROM account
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

/// A stage change made by a sign-in on the row (a re-authentication, EI 1.11): the stage and the sign-in method the
/// sign-in used, in one compare-and-set (DESIGN 3.24.2).
enum RegistrySignedInTransitionStatement: StoreStatement {
    /// New stage, payload and sign-in method, `stage_seq + 1`, only at the expected sequence.
    case transition

    /// Stage code, stage payload, sign-in method code, key, expected sequence.
    typealias Bindings = Parameters<Int64, [UInt8]?, Int64, String, Int64>

    /// The SQL.
    var sql: StaticString {
        "UPDATE account SET stage = ?, stage_detail = ?, sign_in = ?, stage_seq = stage_seq + 1 WHERE account_key = ? AND stage_seq = ?"
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// The sign-in method of a row that records none (`sign_in` 1), learnt after the row was written (DESIGN 3.24.2).
enum RegistrySignInStatement: StoreStatement {
    /// Only while the row's method is not recorded; the stage and its sequence stay.
    case recordUnrecorded

    /// Sign-in method code, key.
    typealias Bindings = Parameters<Int64, String>

    /// The SQL.
    var sql: StaticString { "UPDATE account SET sign_in = ? WHERE account_key = ? AND sign_in = 1" }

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

/// The access compare-and-set of EI 1.36 step 5: `guest → member`, with the stage the same update writes. The upgrade
/// registered the guest with a password, so the row's sign-in method becomes `password` in the same update (DESIGN
/// 3.24.2).
enum RegistryAccessStatement: StoreStatement {
    /// New access, stage and payload, `stage_seq + 1`, only at the expected sequence and while the row is a guest.
    case transition

    /// Access code, stage code, stage payload, sign-in method code, key, expected sequence.
    typealias Bindings = Parameters<Int64, Int64, [UInt8]?, Int64, String, Int64>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE account SET access = ?, stage = ?, stage_detail = ?, sign_in = ?, stage_seq = stage_seq + 1
        WHERE account_key = ? AND stage_seq = ? AND access = 2
        """
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// The retirement half of the joint compare-and-set of EI 1.8: the replaced row retires only while its access is still
/// `guest` and its stage is `active` or `softLoggedOut`.
enum RegistryReplacedGuestStatement: StoreStatement {
    /// `retired(.replacedAtUpgrade)`, `stage_seq + 1`.
    case retire

    /// Stage code, stage payload, guest key.
    typealias Bindings = Parameters<Int64, [UInt8]?, String>

    /// The SQL: stage codes 2 (`active`) and 3 (`softLoggedOut`), access 2 (`guest`).
    var sql: StaticString {
        """
        UPDATE account SET stage = ?, stage_detail = ?, stage_seq = stage_seq + 1
        WHERE account_key = ? AND access = 2 AND stage IN (2, 3)
        """
    }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Inserts one leave a removed guest still owes (EI 1.11).
enum PendingGuestLeaveInsert: StoreStatement {
    /// One row; a repeated row changes nothing.
    case insert

    /// Account key, room ID.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString { "INSERT OR IGNORE INTO pending_guest_leave (account_key, room_id) VALUES (?, ?)" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// The leaves a removed guest still owes, in room order.
enum PendingGuestLeaveQuery: StoreQuery {
    /// The rows of one account.
    case of

    /// The account key.
    typealias Bindings = String
    /// The room ID.
    typealias Row = String

    /// The SQL.
    var sql: StaticString { "SELECT room_id FROM pending_guest_leave WHERE account_key = ? ORDER BY room_id" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Deletes one leave a removed guest owed, after its leave was answered.
enum PendingGuestLeaveDelete: StoreStatement {
    /// One row.
    case one

    /// Account key, room ID.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString { "DELETE FROM pending_guest_leave WHERE account_key = ? AND room_id = ?" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Deletes every leave of an account, when its journal ends.
enum PendingGuestLeaveClear: StoreStatement {
    /// Every row of the account.
    case all

    /// The account key.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM pending_guest_leave WHERE account_key = ?" }

    /// `registry`.
    var module: SchemaModuleID { .accountRegistry }
}

/// Reads of `account_lock` (CR-W12-72).
enum AccountLockQuery: StoreQuery {
    /// Every stored lock.
    case all

    /// No parameters.
    typealias Bindings = NoBindings
    /// One row.
    typealias Row = AccountLockRow

    /// The SQL.
    var sql: StaticString { "SELECT account_key, reason FROM account_lock ORDER BY account_key" }

    /// `account_lock`.
    var module: SchemaModuleID { .accountLock }
}

/// The lock of one account.
enum AccountLockByKeyQuery: StoreQuery {
    /// The row of one key.
    case byKey

    /// The account key.
    typealias Bindings = String
    /// One row.
    typealias Row = AccountLockRow

    /// The SQL.
    var sql: StaticString { "SELECT account_key, reason FROM account_lock WHERE account_key = ?" }

    /// `account_lock`.
    var module: SchemaModuleID { .accountLock }
}

/// One `account_lock` row.
struct AccountLockRow: Sendable, SQLRowDecodable {
    /// The account key's text.
    let key: String
    /// The server's reason, if it gave one.
    let reason: String?

    /// Decodes `account_key, reason`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        key = try row.text(0)
        reason = try row.optionalText(1)
    }
}

/// Writes of `account_lock`.
enum AccountLockStatement: StoreStatement {
    /// Stores the lock of an account the registry lists, replacing its reason; an account without a row stores none.
    case store

    /// Account key, reason, account key.
    typealias Bindings = Parameters<String, String?, String>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO account_lock (account_key, reason)
        SELECT ?, ? WHERE EXISTS (SELECT 1 FROM account WHERE account_key = ?)
        ON CONFLICT (account_key) DO UPDATE SET reason = excluded.reason
        """
    }

    /// `account_lock`.
    var module: SchemaModuleID { .accountLock }
}

/// Removes the lock of an account: lifted, found suspended instead, or the account's row removed.
enum AccountLockClear: StoreStatement {
    /// The account's row.
    case one

    /// The account key.
    typealias Bindings = String

    /// The SQL.
    var sql: StaticString { "DELETE FROM account_lock WHERE account_key = ?" }

    /// `account_lock`.
    var module: SchemaModuleID { .accountLock }
}
