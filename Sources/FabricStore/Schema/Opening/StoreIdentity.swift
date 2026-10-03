package import FabricCore
internal import FabricSQLite

/// Who an account store belongs to and how far its commits have advanced (DC 15): the identity EI's custody
/// check and PN's startup read before and without ownership.
///
/// `storeID` and `commitSeq` come from `store_meta`, `userId` and `deviceId` from the `store_identity` row
/// written when the store is created and never updated (Law 10). `commitSeq` is carried for diagnostics only;
/// rollback detection uses EI's custody watermark (EI 1.7).
///
/// ```swift
/// switch opened.identity {
/// case .written(let identity): checkCustody(of: identity.storeID, boundTo: identity.userId)
/// case .notWritten: showAccountSetup()
/// }
/// ```
package struct StoreIdentity: Sendable, Hashable {
    /// The 16 random bytes that name the store for life.
    package let storeID: StoreID
    /// The account the store is bound to.
    package let userId: UserId
    /// The device the store is bound to.
    package let deviceId: DeviceId
    /// The store's commit counter when the identity was read.
    package let commitSeq: CommitSeq

    /// An identity from its parts; FabricStore builds it from the rows, tests build the value they expect.
    package init(storeID: StoreID, userId: UserId, deviceId: DeviceId, commitSeq: CommitSeq) {
        self.storeID = storeID
        self.userId = userId
        self.deviceId = deviceId
        self.commitSeq = commitSeq
    }
}

/// Whether a readable store's identity row exists yet.
///
/// The row is written by the store's creator (DC 15). A store an older build created before the `datacore`
/// module existed, or one whose creator has not written the row yet, has no identity to report; that is a
/// state of its own instead of an identity with placeholder values.
package enum StoreIdentityState: Sendable, Hashable {
    /// The store is bound to its account and device.
    case written(StoreIdentity)
    /// No `store_identity` row exists yet.
    case notWritten
}

extension StoreIdentityState {
    /// Reads the identity on `connection`, a connection that cannot write the file; `records` is the file's
    /// catalog, so a store without the `datacore` tables is `notWritten` instead of a failed statement.
    ///
    /// An identity row naming a user integer `user_ref` does not hold is `corruptRow`, never `notWritten`.
    static func read(on connection: SQLiteConnection, records: [SchemaModuleRecord]) throws(StoreFailure) -> Self {
        guard records.contains(where: { $0.module == .dataCore }),
            let binding = try StatementRunner.rows(StoreBindingQuery.binding, NoBindings(), on: connection).first
        else {
            return .notWritten
        }
        let meta = try CoreQueries.single(StatementRunner.rows(CoreMetaQuery.meta, NoBindings(), on: connection))
        return .written(
            StoreIdentity(storeID: meta.storeID, userId: binding.userId, deviceId: binding.deviceId, commitSeq: meta.commitSeq))
    }
}

/// The account and device of a `store_identity` row, with the user ID resolved through `user_ref`.
struct StoreBinding: Sendable, SQLRowDecodable {
    /// The bound account.
    let userId: UserId
    /// The bound device.
    let deviceId: DeviceId

    /// Decodes `user_id, device_id`; a `NULL` user ID means `user_nid` names no `user_ref` row.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let userText = try row.optionalText(0)
        let deviceText = try row.text(1)
        guard let userText, let userId = try? UserId(userText) else {
            throw row.failure(0, .outOfRange)
        }
        guard let deviceId = try? DeviceId(deviceText) else {
            throw row.failure(1, .outOfRange)
        }
        self.userId = userId
        self.deviceId = deviceId
    }
}

/// Reads the `store_identity` row (DC 3.1).
enum StoreBindingQuery: StoreQuery {
    /// The one row, if written.
    case binding

    /// No parameters.
    typealias Bindings = NoBindings
    /// The decoded row.
    typealias Row = StoreBinding

    /// The SQL; the left join keeps a dangling `user_nid` visible as a `NULL` user ID.
    var sql: StaticString {
        """
        SELECT u.user_id, i.device_id FROM store_identity AS i
        LEFT JOIN user_ref AS u ON u.user_nid = i.user_nid
        WHERE i.id = 1
        """
    }

    /// `datacore`.
    var module: SchemaModuleID { .dataCore }
}
