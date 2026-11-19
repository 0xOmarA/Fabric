package import FabricCore
package import FabricCrypto
package import FabricStore
internal import os

/// The repository of `identity_pin` (EI 1.5, 1.23): the master key this account pinned for each user on first
/// sight, and whether it verified, acknowledged or saw it change.
///
/// Pins are the one trust input that must be written eagerly: the master key the server publishes replaces the
/// stored one in the transaction that applies a `/keys/query` answer, so the previous key survives only here.
/// `observe` runs in that transaction for every answered user (`DeviceQueryApplication`), right after the
/// cross-signing keys are stored; everything else about trust is computed at read time. Every pin write marks
/// `trust` at the user's scope so readers re-query.
///
/// ```swift
/// _ = try IdentityPins.observe(bob, nid: bobNid, in: &txn)        // inside the query application
/// try IdentityPins.acknowledge(bob, in: &txn)                     // the user accepted the new identity
/// ```
package enum IdentityPins {
    /// Compares the user's stored master key with the pin: pins a first-seen key, and turns a pin whose key
    /// differs into `changedUnacknowledged` (or `verifiedThenChanged` when it was verified), keeping the key
    /// that was trusted as `previous_key`; a key whose private half this store holds is this Mac's own and is pinned
    /// `verified` instead. A user who publishes no valid master key keeps the pin as it is, so
    /// an identity that disappears and returns with another key still shows the change.
    @discardableResult
    package static func observe(_ user: UserId, nid: UserNid, in txn: inout WriteTransaction) throws(StoreFailure)
        -> PinObservation
    {
        guard case .found(let master) = try CrossSigningKeys.key(.master, of: nid, in: txn), master.validity == .valid else {
            return .noIdentity
        }
        switch try pin(of: nid, in: txn) {
        case .confirmedAbsent:
            try write(StoredPin(masterKey: master.publicKey, state: .pinned, previousKey: nil), user: user, nid: nid, in: &txn)
            return .pinnedFirstSight
        case .found(let pin) where pin.masterKey == master.publicKey:
            return .unchanged
        case .found where try heldMaster(is: master.publicKey, in: txn):
            Log.verification.info("the published master key is one this Mac made; pinned as verified")
            try write(StoredPin(masterKey: master.publicKey, state: .verified, previousKey: nil), user: user, nid: nid, in: &txn)
            return .unchanged
        case .found(let pin):
            let changed: StoredPin =
                switch pin.state {
                case .pinned: StoredPin(masterKey: master.publicKey, state: .changedUnacknowledged, previousKey: pin.masterKey)
                case .verified: StoredPin(masterKey: master.publicKey, state: .verifiedThenChanged, previousKey: pin.masterKey)
                case .changedUnacknowledged, .verifiedThenChanged:
                    StoredPin(masterKey: master.publicKey, state: pin.state, previousKey: pin.previousKey)
                }
            Log.verification.notice("a pinned master key changed; the change waits for acknowledgement")
            try write(changed, user: user, nid: nid, in: &txn)
            return .changed
        }
    }

    /// The pin held for `user`.
    package static func pin<Source: CryptoStateSource & ~Copyable>(of user: UserNid, in source: borrowing Source)
        throws(StoreFailure) -> PinLookup
    {
        guard let row = try source.query(PinRead.byUser, user).first else {
            return .confirmedAbsent
        }
        return .found(row)
    }

    /// Marks `master` verified for `user` when it is the key the store publishes for the user now; returns
    /// whether it did. A key that changed in between is never marked (the keys verified are fixed at the
    /// start, C70).
    @discardableResult
    package static func markVerified(_ user: UserId, master: Ed25519PublicKey, in txn: inout WriteTransaction)
        throws(StoreFailure) -> PinUpdate
    {
        let nid = try txn.intern(user)
        guard case .found(let stored) = try CrossSigningKeys.key(.master, of: nid, in: txn), stored.validity == .valid,
            stored.publicKey == master.bytes
        else {
            return .refused
        }
        try write(StoredPin(masterKey: master.bytes, state: .verified, previousKey: nil), user: user, nid: nid, in: &txn)
        try ShareCatchUp.mark([nid], in: &txn)
        return .written
    }

    /// Copies a verification a retired store of this Mac made (EI 1.11 `e2ee.salvageRetired`): `master` becomes
    /// `verified` for `user` when this store pins the same key or none, so a pin of another key (evidence about an older
    /// key) is left alone and this store's own pins are never weakened. Unlike `markVerified` it does not need the key
    /// stored yet: a later `/keys/query` that lists another key turns the copied pin `verifiedThenChanged`.
    @discardableResult
    package static func adoptVerified(_ user: UserId, master: [UInt8], in txn: inout WriteTransaction) throws(StoreFailure) -> PinUpdate {
        let nid = try txn.intern(user)
        switch try pin(of: nid, in: txn) {
        case .confirmedAbsent:
            break
        case .found(let held) where held.masterKey == master && held.state == .pinned:
            break
        case .found:
            return .refused
        }
        try write(StoredPin(masterKey: master, state: .verified, previousKey: nil), user: user, nid: nid, in: &txn)
        return .written
    }

    /// The user accepted the identity the server publishes now: a changed pin becomes `pinned` on the current
    /// key (a verified identity that changed loses its verification, which the new key has not earned). A
    /// held send names the replacement key it showed as `seen`. That acceptance requires the same key and a pin
    /// still in `verifiedThenChanged` (the audit's C-10).
    @discardableResult
    package static func acknowledge(_ user: UserId, seen: [UInt8]? = nil, in txn: inout WriteTransaction) throws(StoreFailure) -> PinUpdate {
        guard case .interned(let nid) = try txn.lookup(user), case .found(let pin) = try pin(of: nid, in: txn) else {
            return .refused
        }
        if let seen, pin.state != .verifiedThenChanged || seen != pin.masterKey {
            Log.verification.notice("the shown identity key no longer matches a verified change")
            return .refused
        }
        switch pin.state {
        case .changedUnacknowledged, .verifiedThenChanged:
            try write(StoredPin(masterKey: pin.masterKey, state: .pinned, previousKey: nil), user: user, nid: nid, in: &txn)
            return .written
        case .pinned, .verified:
            return .refused
        }
    }

    /// The user withdrew a verification: a verified pin becomes `pinned` on the same key.
    @discardableResult
    package static func withdraw(_ user: UserId, in txn: inout WriteTransaction) throws(StoreFailure) -> PinUpdate {
        guard case .interned(let nid) = try txn.lookup(user), case .found(let pin) = try pin(of: nid, in: txn),
            case .verified = pin.state
        else {
            return .refused
        }
        try write(StoredPin(masterKey: pin.masterKey, state: .pinned, previousKey: nil), user: user, nid: nid, in: &txn)
        return .written
    }

    /// Whether this store holds the master private key whose public half is `publicKey`: only this account's own
    /// master can match, and only one this Mac generated, restored or was given, so a change to it is not a change
    /// another party made (an upload whose confirmation read lagged, EI 1.28 step 3).
    private static func heldMaster(is publicKey: [UInt8], in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let held) = try PrivateKeyStore.key(.master, in: txn) else {
            return false
        }
        return held.publicKey == publicKey
    }

    /// Upserts one pin and marks `trust` at the user.
    private static func write(_ pin: StoredPin, user: UserId, nid: UserNid, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        try txn.execute(
            PinUpsert.upsert, Parameters(nid, pin.masterKey, pin.state, pin.previousKey), effect: .changes([.trust: [.user(user)]]))
    }
}

/// `identity_pin.state` (EI 1.5): how this account holds a user's master key.
package enum PinState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Pinned on first sight.
    case pinned = 1
    /// Verified by this account.
    case verified = 2
    /// The pinned key changed and the change is not acknowledged.
    case changedUnacknowledged = 3
    /// A verified key changed.
    case verifiedThenChanged = 4
}

/// One stored pin.
package struct StoredPin: Sendable, Equatable, SQLRowDecodable {
    /// The master key the pin holds now (the published one, also after a change).
    package let masterKey: [UInt8]
    /// How the key is held.
    package let state: PinState
    /// The key that was trusted before a change; present exactly in the two changed states.
    package let previousKey: [UInt8]?

    /// A pin from its parts.
    package init(masterKey: [UInt8], state: PinState, previousKey: [UInt8]?) {
        self.masterKey = masterKey
        self.state = state
        self.previousKey = previousKey
    }

    /// Decodes `master_key, state, previous_key`.
    package init(row: borrowing RowCursor) throws(StoreFailure) {
        masterKey = try row.blob(0)
        state = try row.code(PinState.self, 1)
        previousKey = try row.optionalBlob(2)
    }
}

/// What a transaction knows about one user's pin.
package enum PinLookup: Sendable, Equatable {
    /// A pin is held.
    case found(StoredPin)
    /// No pin: the user's master key was never seen.
    case confirmedAbsent
}

/// What `observe` did.
package enum PinObservation: Sendable, Equatable {
    /// The user publishes no valid master key; the pin, if any, is untouched.
    case noIdentity
    /// The key was seen for the first time and pinned.
    case pinnedFirstSight
    /// The key equals the pinned one.
    case unchanged
    /// The key differs from the pinned one; the pin now records the change.
    case changed
}

/// Whether a pin write happened.
package enum PinUpdate: Sendable, Equatable {
    /// The pin was written.
    case written
    /// The pin was not in a state the operation applies to (or the key no longer matches).
    case refused
}

/// Reads one pin.
private enum PinRead: StoreQuery {
    /// By user.
    case byUser

    /// The user.
    typealias Bindings = UserNid
    /// The pin.
    typealias Row = StoredPin

    /// The SQL.
    var sql: StaticString { "SELECT master_key, state, previous_key FROM identity_pin WHERE user_nid = ?" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Writes one pin.
private enum PinUpsert: StoreStatement {
    /// The upsert.
    case upsert

    /// User, master key, state and previous key.
    typealias Bindings = Parameters<UserNid, [UInt8], PinState, [UInt8]?>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO identity_pin (user_nid, master_key, state, previous_key) VALUES (?1, ?2, ?3, ?4)
        ON CONFLICT (user_nid) DO UPDATE SET master_key = ?2, state = ?3, previous_key = ?4
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
