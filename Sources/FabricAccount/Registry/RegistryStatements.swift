internal import FabricStore

/// Every row of the registry's `account` table in display order.
enum RegistryAllQuery {
    /// The rows.
    static let all: some StoreQuery<NoBindings, AccountRow> = RegistryModule.query(
        """
        SELECT account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal, access, replaces, sign_in
        FROM account ORDER BY ordinal, account_key
        """
    )
}

/// One row of the registry's `account` table.
enum RegistryRowQuery {
    /// The row of one key.
    /// Binds the account key.
    static let byKey: some StoreQuery<String, AccountRow> = RegistryModule.query(
        """
        SELECT account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal, access, replaces, sign_in
        FROM account WHERE account_key = ?
        """
    )
}

/// Inserts a new account row.
enum RegistryInsertStatement {
    /// The row at sequence 0, last in display order.
    /// Key, user, device, homeserver, stage code, stage payload, access code, replaced guest, sign-in method code.
    static let insert: some StoreStatement<
        Parameters<String, String, String, String, Int64, [UInt8]?, Int64, String?, Int64>
    > = RegistryModule.statement(
        """
        INSERT INTO account (account_key, user_id, device_id, homeserver, stage, stage_detail, stage_seq, ordinal, access, replaces, sign_in)
        SELECT ?, ?, ?, ?, ?, ?, 0, coalesce(max(ordinal), 0) + 1, ?, ?, ? FROM account
        """
    )
}

/// The compare-and-set transition of EI 1.8.
enum RegistryTransitionStatement {
    /// New stage and payload, `stage_seq + 1`, only at the expected sequence.
    /// Stage code, stage payload, key, expected sequence.
    static let transition: some StoreStatement<Parameters<Int64, [UInt8]?, String, Int64>> = RegistryModule.statement(
        "UPDATE account SET stage = ?, stage_detail = ?, stage_seq = stage_seq + 1 WHERE account_key = ? AND stage_seq = ?"
    )
}

/// A stage change made by a sign-in on the row (a re-authentication, EI 1.11): the stage and the sign-in method the
/// sign-in used, in one compare-and-set (DESIGN 3.24.2).
enum RegistrySignedInTransitionStatement {
    /// New stage, payload and sign-in method, `stage_seq + 1`, only at the expected sequence.
    /// Stage code, stage payload, sign-in method code, key, expected sequence.
    static let transition: some StoreStatement<Parameters<Int64, [UInt8]?, Int64, String, Int64>> = RegistryModule.statement(
        "UPDATE account SET stage = ?, stage_detail = ?, sign_in = ?, stage_seq = stage_seq + 1 WHERE account_key = ? AND stage_seq = ?"
    )
}

/// The sign-in method of a row that records none (`sign_in` 1), learnt after the row was written (DESIGN 3.24.2).
enum RegistrySignInStatement {
    /// Only while the row's method is not recorded; the stage and its sequence stay.
    /// Sign-in method code, key.
    static let recordUnrecorded: some StoreStatement<Parameters<Int64, String>> = RegistryModule.statement(
        "UPDATE account SET sign_in = ? WHERE account_key = ? AND sign_in = 1"
    )
}

/// Removes a row at the expected sequence.
enum RegistryRemoveStatement {
    /// Key, expected sequence.
    static let remove: some StoreStatement<Parameters<String, Int64>> = RegistryModule.statement(
        "DELETE FROM account WHERE account_key = ? AND stage_seq = ?"
    )
}

/// The access compare-and-set of EI 1.36 step 5: `guest → member`, with the stage the same update writes. The upgrade
/// registered the guest with a password, so the row's sign-in method becomes `password` in the same update (DESIGN
/// 3.24.2).
enum RegistryAccessStatement {
    /// New access, stage and payload, `stage_seq + 1`, only at the expected sequence and while the row is a guest.
    /// Access code, stage code, stage payload, sign-in method code, key, expected sequence.
    static let transition: some StoreStatement<Parameters<Int64, Int64, [UInt8]?, Int64, String, Int64>> = RegistryModule.statement(
        """
        UPDATE account SET access = ?, stage = ?, stage_detail = ?, sign_in = ?, stage_seq = stage_seq + 1
        WHERE account_key = ? AND stage_seq = ? AND access = 2
        """
    )
}

/// The retirement half of the joint compare-and-set of EI 1.8: the replaced row retires only while its access is still
/// `guest` and its stage is `active` or `softLoggedOut`.
enum RegistryReplacedGuestStatement {
    /// `retired(.replacedAtUpgrade)`, `stage_seq + 1`.
    /// Stage code, stage payload, guest key.
    /// Stage codes 2 (`active`) and 3 (`softLoggedOut`), access 2 (`guest`).
    static let retire: some StoreStatement<Parameters<Int64, [UInt8]?, String>> = RegistryModule.statement(
        """
        UPDATE account SET stage = ?, stage_detail = ?, stage_seq = stage_seq + 1
        WHERE account_key = ? AND access = 2 AND stage IN (2, 3)
        """
    )
}

/// Inserts one leave a removed guest still owes (EI 1.11).
enum PendingGuestLeaveInsert {
    /// One row; a repeated row changes nothing.
    /// Account key, room ID.
    static let insert: some StoreStatement<Parameters<String, String>> = RegistryModule.statement(
        "INSERT OR IGNORE INTO pending_guest_leave (account_key, room_id) VALUES (?, ?)"
    )
}

/// The leaves a removed guest still owes, in room order.
enum PendingGuestLeaveQuery {
    /// Binds the account key.
    static let of: some StoreQuery<String, String> = RegistryModule.query(
        "SELECT room_id FROM pending_guest_leave WHERE account_key = ? ORDER BY room_id"
    )
}

/// Deletes one leave a removed guest owed, after its leave was answered.
enum PendingGuestLeaveDelete {
    /// Account key, room ID.
    static let one: some StoreStatement<Parameters<String, String>> = RegistryModule.statement(
        "DELETE FROM pending_guest_leave WHERE account_key = ? AND room_id = ?"
    )
}

/// Deletes every leave of an account, when its journal ends.
enum PendingGuestLeaveClear {
    /// Binds the account key.
    static let all: some StoreStatement<String> = RegistryModule.statement("DELETE FROM pending_guest_leave WHERE account_key = ?")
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
