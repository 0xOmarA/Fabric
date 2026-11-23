package import FabricCore
package import FabricCrypto
package import FabricStore

/// The repository of `device` (EI 1.5, 1.14): every device of every tracked user as the server last listed it,
/// with the keys first seen for its ID.
///
/// A device's keys never change in the store: a listing with other keys for a known device ID keeps the first
/// keys and sets `conflict`, and such a device is never a recipient (C64). A device the server stops listing is
/// marked `deleted` and kept, so messages it sent stay attributable.
///
/// ```swift
/// switch try DeviceStore.upsertListed(validated, user: bobNid, in: &txn) { ... }
/// let senders = try DeviceStore.devices(withCurve: senderKey, in: txn)
/// ```
package enum DeviceStore {
    /// Every stored device of `user`, listed or deleted, in device ID order.
    package static func devices<Source: CryptoStateSource & ~Copyable>(
        of user: UserNid, in source: borrowing Source
    ) throws(StoreFailure) -> [StoredDevice] {
        try source.query(DeviceByUserQuery.byUser, user).map(\.device)
    }

    /// The device `id` of `user`.
    package static func device<Source: CryptoStateSource & ~Copyable>(
        _ id: DeviceId, of user: UserNid, in source: borrowing Source
    ) throws(StoreFailure) -> DeviceLookup {
        guard let row = try source.query(DeviceByIdQuery.one, Parameters(user, id.rawValue)).first else {
            return .confirmedAbsent
        }
        return .found(row.device)
    }

    /// Every stored device whose identity key is `curve`, of any user (several users may claim one key; the
    /// caller matches the sender).
    package static func devices<Source: CryptoStateSource & ~Copyable>(
        withCurve curve: Curve25519PublicKey, in source: borrowing Source
    ) throws(StoreFailure) -> [StoredDevice] {
        try source.query(DeviceByCurveQuery.byCurve, curve.bytes).map(\.device)
    }

    /// Stores a device the server lists: a new ID is inserted, a known ID with the same keys is marked listed
    /// again with the newest signed bytes, and a known ID with other keys keeps its first keys and is marked
    /// `serverChangedKeys` (C64).
    package static func upsertListed(
        _ device: ValidatedDevice, user: UserNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> DeviceUpsert {
        let scope = DirtyScope.user(device.owner)
        switch try self.device(device.id, of: user, in: txn) {
        case .confirmedAbsent:
            try txn.execute(
                DeviceInsert.insert,
                Parameters(user, device.id.rawValue, device.ed25519.bytes, device.curve25519.bytes, device.signedJSON),
                effect: .changes([.trust: [scope]]))
            return .inserted
        case .found(let stored) where stored.ed25519 == device.ed25519 && stored.curve25519 == device.curve25519:
            try txn.execute(
                DeviceRelist.relist, Parameters(device.signedJSON, user, device.id.rawValue),
                effect: .changes([.trust: [scope]]))
            return stored.listing == .listed ? .unchanged : .relisted
        case .found(let stored) where stored.listing != .listed:
            // The server stopped listing this ID and now lists it with other keys: a new device under a reused ID (a
            // re-login that keeps its device ID). The old device is gone, so nothing is substituted; other clients forget
            // a deleted device and take the new one as new. Its keys replace the old ones and every share the old device
            // held goes, so the new one is planned like any new device, from the next message on (the owner's report 9,
            // 2026-11-22: before, it stayed refused for good, and no message from Fabric reached it).
            try txn.execute(
                DeviceReplace.replace,
                Parameters(device.ed25519.bytes, device.curve25519.bytes, device.signedJSON, user, device.id.rawValue),
                effect: .changes([.trust: [scope]]))
            try txn.execute(DeviceSharesForget.forget, Parameters(user, device.id.rawValue), effect: .bookkeeping)
            return .replacedAfterDeletion
        case .found(let stored):
            if case .none = stored.conflict {
                try txn.execute(
                    DeviceMark.conflict, Parameters(user, device.id.rawValue), effect: .changes([.trust: [scope]]))
            }
            return .keysChanged
        }
    }

    /// Marks every listed device of `user` whose ID is not in `listed` as deleted; returns how many changed.
    package static func markUnlisted(
        _ owner: UserId, user: UserNid, keeping listed: Set<DeviceId>, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> Int {
        let gone = try devices(of: user, in: txn).filter { $0.listing == .listed && !listed.contains($0.id) }
        for device in gone {
            try txn.execute(
                DeviceMark.deleted, Parameters(user, device.id.rawValue), effect: .changes([.trust: [.user(owner)]]))
        }
        return gone.count
    }
}

/// What a transaction knows about one device.
package enum DeviceLookup: Sendable, Equatable {
    /// The store holds the device.
    case found(StoredDevice)
    /// The store holds no device with that ID for that user.
    case confirmedAbsent
}

/// What `upsertListed` did.
package enum DeviceUpsert: Sendable, Equatable {
    /// A device seen for the first time.
    case inserted
    /// Already listed with the same keys.
    case unchanged
    /// Listed again after being deleted, with the same keys.
    case relisted
    /// Listed with other keys while listed: refused, the first keys kept, the device marked `serverChangedKeys`.
    case keysChanged
    /// Listed with other keys after the server had stopped listing it: a new device under a reused ID, stored with its
    /// new keys and no share of the old device's.
    case replacedAfterDeletion
}

/// A device as stored.
package struct StoredDevice: Sendable, Equatable {
    /// The owner's integer.
    package let user: UserNid
    /// The device ID.
    package let id: DeviceId
    /// The device's signing key.
    package let ed25519: Ed25519PublicKey
    /// The device's identity key.
    package let curve25519: Curve25519PublicKey
    /// The `device_keys` object exactly as received.
    package let signedJSON: [UInt8]
    /// Whether the server still lists it.
    package let listing: DeviceListing
    /// Whether the server ever presented other keys for it.
    package let conflict: KeyConflict
    /// The commit that first stored it.
    package let firstSeen: CommitSeq
}

/// One `device` row.
private struct DeviceRow: SQLRowDecodable, Sendable {
    /// The decoded row.
    let device: StoredDevice

    /// Decodes `user_nid, device_id, ed25519, curve25519, signed_json, listing, conflict, first_seen_seq`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let user = try row.userNid(0)
        let text = try row.text(1)
        let id: DeviceId
        do {
            id = try DeviceId(text)
        } catch {
            throw row.failure(1, .outOfRange)
        }
        device = StoredDevice(
            user: user, id: id, ed25519: try row.ed25519(2), curve25519: try row.curve25519(3), signedJSON: try row.blob(4),
            listing: try row.code(DeviceListing.self, 5), conflict: try row.code(KeyConflict.self, 6),
            firstSeen: try row.commitSeq(7))
    }
}

/// Reads the devices of one user.
private enum DeviceByUserQuery: StoreQuery {
    /// Every device of one user.
    case byUser

    /// The user.
    typealias Bindings = UserNid
    /// The rows.
    typealias Row = DeviceRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT user_nid, device_id, ed25519, curve25519, signed_json, listing, conflict, first_seen_seq
        FROM device WHERE user_nid = ? ORDER BY device_id
        """
    }

    /// Runs per recipient list and per query response.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads the devices with one identity key.
private enum DeviceByCurveQuery: StoreQuery {
    /// Every device with one identity key.
    case byCurve

    /// The key bytes.
    typealias Bindings = [UInt8]
    /// The rows.
    typealias Row = DeviceRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT user_nid, device_id, ed25519, curve25519, signed_json, listing, conflict, first_seen_seq
        FROM device WHERE curve25519 = ? ORDER BY user_nid, device_id
        """
    }

    /// Runs per to-device sender.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads one device.
private enum DeviceByIdQuery: StoreQuery {
    /// By user and ID.
    case one

    /// The user and the device ID.
    typealias Bindings = Parameters<UserNid, String>
    /// The row.
    typealias Row = DeviceRow

    /// The SQL.
    var sql: StaticString {
        """
        SELECT user_nid, device_id, ed25519, curve25519, signed_json, listing, conflict, first_seen_seq
        FROM device WHERE user_nid = ? AND device_id = ?
        """
    }

    /// Runs per listed device of a query response.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts a listed device.
private enum DeviceInsert: StoreStatement {
    /// The insert, first seen in this commit.
    case insert

    /// User, device ID, keys and signed bytes.
    typealias Bindings = Parameters<UserNid, String, [UInt8], [UInt8], [UInt8]>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO device (user_nid, device_id, ed25519, curve25519, signed_json, listing, conflict, first_seen_seq)
        VALUES (?, ?, ?, ?, ?, 1, 1, (SELECT commit_seq + 1 FROM store_meta WHERE id = 1))
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Lists a known device again with its newest signed bytes.
private enum DeviceRelist: StoreStatement {
    /// The update.
    case relist

    /// Signed bytes, user and device ID.
    typealias Bindings = Parameters<[UInt8], UserNid, String>

    /// The SQL.
    var sql: StaticString { "UPDATE device SET signed_json = ?, listing = 1 WHERE user_nid = ? AND device_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Gives a deleted device's ID the keys of the new device listed under it, listed and with no conflict, first seen now.
private enum DeviceReplace: StoreStatement {
    /// The update.
    case replace

    /// The new keys and signed bytes, the user and the device ID.
    typealias Bindings = Parameters<[UInt8], [UInt8], [UInt8], UserNid, String>

    /// The SQL.
    var sql: StaticString {
        """
        UPDATE device SET ed25519 = ?, curve25519 = ?, signed_json = ?, listing = 1, conflict = 1,
          first_seen_seq = (SELECT commit_seq + 1 FROM store_meta WHERE id = 1)
        WHERE user_nid = ? AND device_id = ?
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Forgets every share of one device ID, so a new device under it is planned as new.
private enum DeviceSharesForget: StoreStatement {
    /// The delete.
    case forget

    /// The user and the device ID.
    typealias Bindings = Parameters<UserNid, String>

    /// The SQL.
    var sql: StaticString { "DELETE FROM key_share WHERE user_nid = ? AND device_id = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Marks one device.
private enum DeviceMark: StoreStatement {
    /// No longer listed.
    case deleted
    /// Listed with other keys.
    case conflict

    /// User and device ID.
    typealias Bindings = Parameters<UserNid, String>

    /// The SQL.
    var sql: StaticString {
        switch self {
        case .deleted: "UPDATE device SET listing = 2 WHERE user_nid = ? AND device_id = ?"
        case .conflict: "UPDATE device SET conflict = 2 WHERE user_nid = ? AND device_id = ?"
        }
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
