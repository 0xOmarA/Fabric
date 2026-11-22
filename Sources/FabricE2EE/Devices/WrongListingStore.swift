package import FabricCore
package import FabricStore

/// The repository of `wrong_listing` (module version 14, EI 1.14): the devices a user's last answered `/keys/query` listed
/// and Fabric refused (`DeviceKeysValidation`), with why. Such a device is never stored as a device, so no sharing choice
/// gives it a key, not even every device; it is kept only so the person's devices that cannot read what is sent are
/// counted, with the reason "listed wrongly by the server", and no control beside it: nothing the user does changes it.
/// An ID of a device Fabric already stores is never one: that device keeps its known keys, as a known device listed with
/// other keys does (C64), and still reads what is sent.
///
/// An answer replaces the user's rows (`replace`); untracking the user removes them. Each write marks `trust` at the user,
/// so the composer's row and the person's page follow it.
///
/// ```swift
/// try WrongListingStore.replace([WrongListing(device: "ODD", refusal: .deviceMismatch)], of: bob, nid: nid, in: &txn)
/// let wrong = try WrongListingStore.listings(of: nid, in: snapshot)
/// ```
package enum WrongListingStore {
    /// Makes `listings` the wrongly listed devices of `user`, as the answer just applied lists them.
    package static func replace(_ listings: [WrongListing], of user: UserId, nid: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        let stored = try txn.query(WrongListingQuery.ofUser, nid)
        guard stored != listings.sorted() else {
            return
        }
        try txn.execute(WrongListingDelete.ofUser, nid, effect: .changes([.trust: [.user(user)]]))
        for listing in listings {
            try txn.execute(
                WrongListingWrite.insert, Parameters(nid, listing.device, listing.refusal), effect: .changes([.trust: [.user(user)]]))
        }
    }

    /// Removes `user`'s rows: the user is no longer tracked, so no list of theirs is current.
    package static func forget(_ user: UserId, nid: UserNid, in txn: inout WriteTransaction) throws(StoreFailure) {
        try txn.execute(WrongListingDelete.ofUser, nid, effect: .changes([.trust: [.user(user)]]))
    }

    /// Every device ID of `user` that gets no room keys because its keys don't check out, in device order: the devices the
    /// last answer listed wrongly, and the listed devices whose keys the server changed while they stayed listed (C64), which
    /// are never recipients either. What the composer's line, a sent message's menu and the person's page count, so a device
    /// left out is never left out silently (the owner's report 9 of 2026-11-22).
    package static func refusedDevices<Source: CryptoStateSource & ~Copyable>(of user: UserNid, in source: borrowing Source)
        throws(StoreFailure) -> [String]
    {
        let wrong = try listings(of: user, in: source).map(\.device)
        let changed = try DeviceStore.devices(of: user, in: source).filter { $0.listing == .listed && $0.conflict == .serverChangedKeys }
            .map(\.id.rawValue)
        return Array(Set(wrong + changed)).sorted()
    }

    /// The wrongly listed devices of `user`, in device order.
    package static func listings<Source: CryptoStateSource & ~Copyable>(of user: UserNid, in source: borrowing Source) throws(StoreFailure)
        -> [WrongListing]
    {
        try source.query(WrongListingQuery.ofUser, user)
    }
}

/// One device a server listed and Fabric refused.
package struct WrongListing: Sendable, Hashable, Comparable, SQLRowDecodable {
    /// The device ID the server listed it under, as listed.
    package let device: String
    /// Why the listing was refused.
    package let refusal: ListingRefusal

    /// A listing from its parts.
    package init(device: String, refusal: ListingRefusal) {
        self.device = device
        self.refusal = refusal
    }

    /// Decodes `device_id, reason`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        device = try row.text(0)
        refusal = try row.code(ListingRefusal.self, 1)
    }

    /// Device order.
    package static func < (lhs: WrongListing, rhs: WrongListing) -> Bool {
        (lhs.device, lhs.refusal.rawValue) < (rhs.device, rhs.refusal.rawValue)
    }
}

/// Why a listed device was refused (`wrong_listing.reason`); the stored code of each case never changes.
package enum ListingRefusal: Int64, PersistedCode, CaseIterable, Sendable {
    /// The object names another user than it is listed under.
    case userMismatch = 1
    /// The object names another device than it is listed under.
    case deviceMismatch = 2
    /// The Ed25519 or the Curve25519 key named for the device is missing (the stored name is kept from when any other
    /// key also refused the device).
    case keysNotExactlyOnePair = 3
    /// A key does not decode as a valid key.
    case invalidKey = 4
    /// No signature by the device's own key.
    case unsigned = 5
    /// The self-signature does not verify.
    case invalidSignature = 6
    /// The received bytes have no canonical form.
    case uncanonical = 7
    /// The object does not decode as device keys.
    case malformed = 8

    /// The refusal of a validation's `rejection`.
    package init(_ rejection: DeviceKeysRejection) {
        switch rejection {
        case .userMismatch: self = .userMismatch
        case .deviceMismatch: self = .deviceMismatch
        case .keysNotExactlyOnePair: self = .keysNotExactlyOnePair
        case .invalidKey: self = .invalidKey
        case .unsigned: self = .unsigned
        case .invalidSignature: self = .invalidSignature
        case .uncanonical: self = .uncanonical
        }
    }
}

/// A user's rows.
private enum WrongListingQuery: StoreQuery {
    /// By user, in device order.
    case ofUser

    /// The user.
    typealias Bindings = UserNid
    /// One listing.
    typealias Row = WrongListing

    /// The SQL.
    var sql: StaticString { "SELECT device_id, reason FROM wrong_listing WHERE user_nid = ?1 ORDER BY device_id, reason" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Removes a user's rows.
private enum WrongListingDelete: StoreStatement {
    /// By user.
    case ofUser

    /// The user.
    typealias Bindings = UserNid

    /// The SQL.
    var sql: StaticString { "DELETE FROM wrong_listing WHERE user_nid = ?1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes one row.
private enum WrongListingWrite: StoreStatement {
    /// The insert; a device listed twice keeps its first refusal.
    case insert

    /// The user, the device ID and the refusal.
    typealias Bindings = Parameters<UserNid, String, ListingRefusal>

    /// The SQL.
    var sql: StaticString {
        "INSERT INTO wrong_listing (user_nid, device_id, reason) VALUES (?1, ?2, ?3) ON CONFLICT (user_nid, device_id) DO NOTHING"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
