package import FabricCore
package import FabricCrypto
package import FabricStore

/// The repository of `olm_account` (EI 1.5, 1.13): the device's identity keys, its sealed private keys, the
/// signed device keys with their publication state, and the key-ID counter.
///
/// Reserving key IDs is part of one-time and fallback key generation, so it advances the custody watermark
/// (EI 1.7); the boot-session counter jump and the publication state do not produce outbound output and
/// leave it alone.
///
/// ```swift
/// let reservation = try OlmAccountStore.reserveKeyIds(try KeyIdCount(51), in: &txn)
/// // reservation.ids are fresh, reservation.watermark goes into the upload intent's payload
/// ```
package enum OlmAccountStore {
    /// The account as `source` sees it.
    package static func account<Source: CryptoStateSource & ~Copyable>(
        in source: borrowing Source
    ) throws(StoreFailure) -> OlmAccountRead {
        guard let row = try source.query(AccountQuery.read, NoBindings()).first else {
            return .confirmedAbsent
        }
        let secrets = try CryptoStateCodec.open(row.secrets, as: OlmAccountSecrets.self, at: secretsLocation, in: source)
        guard secrets.identityKey.publicKey == row.identityKey, secrets.signingKey.publicKey == row.signingKey else {
            throw secretsLocation.corrupt()
        }
        return .found(
            StoredOlmAccount(
                secrets: secrets, nextKeyCounter: row.nextKeyCounter, deviceKeys: row.deviceKeys,
                deviceKeysState: row.deviceKeysState))
    }

    /// How far the signed device keys got towards the server, read without opening the sealed secrets.
    package static func deviceKeysState<Source: CryptoStateSource & ~Copyable>(
        in source: borrowing Source
    ) throws(StoreFailure) -> DeviceKeysStateRead {
        guard let row = try source.query(DeviceKeysStateQuery.read, NoBindings()).first else {
            return .confirmedAbsent
        }
        return .found(row.state)
    }

    /// Creates the account row at device creation; a second account is a constraint failure.
    package static func create(_ account: NewOlmAccount, in txn: inout WriteTransaction) throws(StoreFailure) {
        let sealed = try CryptoStateCodec.seal(account.secrets, at: secretsLocation, in: txn)
        try txn.execute(
            AccountInsert.insert,
            Parameters(
                account.secrets.identityKey.publicKey.bytes, account.secrets.signingKey.publicKey.bytes, sealed,
                account.deviceKeys, Publication.unpublished),
            effect: .bookkeeping)
    }

    /// Records how far the signed device keys got towards the server; the account must exist, so a store
    /// without one fails instead of silently recording nothing. The state is a trust input: the silent cross-signing
    /// bootstrap starts only once it is `published` (EI 1.12), so `CrossSigningReadinessLoop`, which reads after
    /// trust commits, wakes on the commit that records the publication.
    package static func setDeviceKeysState(_ state: Publication, in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try counter(in: txn)
        try txn.execute(DeviceKeysStateUpdate.set, state, effect: .changes([.trust: [.account]]))
    }

    /// Reserves `count` fresh key IDs and advances the custody watermark: the IDs exist only for keys this
    /// transaction generates (EI 1.7, 1.13).
    package static func reserveKeyIds(
        _ count: KeyIdCount, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> KeyIdReservation {
        let first = try counter(in: txn)
        let end = first.value.addingReportingOverflow(count.value)
        guard !end.overflow else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "olm_account.next_key_counter is exhausted"))
        }
        try txn.execute(CounterUpdate.set, end.partialValue, effect: .bookkeeping)
        let watermark = try IdentityBindingStore.advanceWatermark(in: &txn)
        let ids = try (first.value..<end.partialValue).map { value throws(StoreFailure) in
            try keyCounter(value).keyId
        }
        return KeyIdReservation(ids: ids, watermark: watermark)
    }

    /// Advances the counter to the next multiple of 2^32 at a boot-session change, so a store restored with
    /// its Keychain item never draws an ID a discarded timeline uploaded (EI 1.7); returns the new counter.
    package static func jumpKeyCounterToNextEpoch(in txn: inout WriteTransaction) throws(StoreFailure) -> KeyCounter {
        let current = try counter(in: txn)
        let epoch = (current.value >> 32).addingReportingOverflow(1)
        guard !epoch.overflow, epoch.partialValue <= Int64.max >> 32 else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "olm_account.next_key_counter is exhausted"))
        }
        let jumped = try keyCounter(epoch.partialValue << 32)
        try txn.execute(CounterUpdate.set, jumped.value, effect: .bookkeeping)
        return jumped
    }

    /// Where the sealed account secrets live.
    package static let secretsLocation = SealedLocation(table: "olm_account", column: "secrets", rowKey: RowKey.singleton)

    /// The current counter; the account must exist.
    private static func counter(in txn: borrowing WriteTransaction) throws(StoreFailure) -> KeyCounter {
        guard let raw = try txn.query(CounterQuery.read, NoBindings()).first else {
            throw missingRow("olm_account")
        }
        return try keyCounter(raw)
    }

    /// A counter value computed inside a write, where an invalid value is a store invariant failure.
    private static func keyCounter(_ value: Int64) throws(StoreFailure) -> KeyCounter {
        do {
            return try KeyCounter(value)
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "olm_account.next_key_counter \(value)"))
        }
    }
}

/// What a transaction knows about the Olm account.
package enum OlmAccountRead: Sendable {
    /// The account exists.
    case found(StoredOlmAccount)
    /// The store holds no account yet (before device creation).
    case confirmedAbsent
}

/// What a transaction knows about the device keys' publication.
package enum DeviceKeysStateRead: Sendable, Equatable {
    /// The account exists and its device keys got this far.
    case found(Publication)
    /// The store holds no account yet (before device creation).
    case confirmedAbsent
}

/// The Olm account as stored. Unloggable: it holds the device's private keys.
package struct StoredOlmAccount: Sendable, CustomReflectable {
    /// The identity and signing private keys; their public halves equal the stored public columns.
    package let secrets: OlmAccountSecrets
    /// The next key-ID counter value.
    package let nextKeyCounter: KeyCounter
    /// The exact signed `device_keys` bytes.
    package let deviceKeys: [UInt8]
    /// How far the device keys got towards the server.
    package let deviceKeysState: Publication

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A new account to store at device creation. Unloggable: it holds the device's private keys.
package struct NewOlmAccount: Sendable, CustomReflectable {
    /// The identity and signing private keys.
    package let secrets: OlmAccountSecrets
    /// The exact signed `device_keys` bytes that will be uploaded.
    package let deviceKeys: [UInt8]

    /// An account from its parts.
    package init(secrets: OlmAccountSecrets, deviceKeys: [UInt8]) {
        self.secrets = secrets
        self.deviceKeys = deviceKeys
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// Fresh key IDs together with the custody watermark of the transaction that reserved them.
package struct KeyIdReservation: Sendable, Equatable {
    /// The IDs, in counter order.
    package let ids: [PreKeyId]
    /// The watermark the upload of these keys must see mirrored before it is issued (EI 1.7).
    package let watermark: CustodyWatermark
}

/// One `olm_account` row with the secrets still sealed.
private struct AccountRow: SQLRowDecodable, Sendable {
    /// `curve25519`.
    let identityKey: Curve25519PublicKey
    /// `ed25519`.
    let signingKey: Ed25519PublicKey
    /// `secrets`.
    let secrets: SealedBlob
    /// `next_key_counter`.
    let nextKeyCounter: KeyCounter
    /// `device_keys`.
    let deviceKeys: [UInt8]
    /// `device_keys_state`.
    let deviceKeysState: Publication

    /// Decodes the row; invalid keys, a negative counter or an unknown code are `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        identityKey = try row.curve25519(0)
        signingKey = try row.ed25519(1)
        secrets = try row.sealed(2)
        let rawCounter = try row.int64(3)
        do {
            nextKeyCounter = try KeyCounter(rawCounter)
        } catch {
            throw row.failure(3, .outOfRange)
        }
        deviceKeys = try row.blob(4)
        deviceKeysState = try row.code(Publication.self, 5)
    }
}

/// Reads the account row.
private enum AccountQuery: StoreQuery {
    /// The one row.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The row with sealed secrets.
    typealias Row = AccountRow

    /// The SQL.
    var sql: StaticString {
        "SELECT curve25519, ed25519, secrets, next_key_counter, device_keys, device_keys_state FROM olm_account WHERE id = 1"
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// The publication state of the account row.
private struct DeviceKeysStateRow: SQLRowDecodable, Sendable {
    /// `device_keys_state`.
    let state: Publication

    /// Decodes the row; an unknown code is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        state = try row.code(Publication.self, 0)
    }
}

/// Reads the device keys' publication state alone.
private enum DeviceKeysStateQuery: StoreQuery {
    /// The state.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The state.
    typealias Row = DeviceKeysStateRow

    /// The SQL.
    var sql: StaticString { "SELECT device_keys_state FROM olm_account WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Reads the key-ID counter alone.
private enum CounterQuery: StoreQuery {
    /// The counter.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The raw counter.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT next_key_counter FROM olm_account WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Inserts the account row with counter 0.
private enum AccountInsert: StoreStatement {
    /// The insert.
    case insert

    /// Identity key, signing key, sealed secrets, device keys and publication state.
    typealias Bindings = Parameters<[UInt8], [UInt8], SealedBlob, [UInt8], Publication>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO olm_account (id, curve25519, ed25519, secrets, next_key_counter, device_keys, device_keys_state)
        VALUES (1, ?, ?, ?, 0, ?, ?)
        """
    }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sets the device keys' publication state.
private enum DeviceKeysStateUpdate: StoreStatement {
    /// The update.
    case set

    /// The publication state.
    typealias Bindings = Publication

    /// The SQL.
    var sql: StaticString { "UPDATE olm_account SET device_keys_state = ? WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Sets the key-ID counter.
private enum CounterUpdate: StoreStatement {
    /// The update.
    case set

    /// The new counter.
    typealias Bindings = Int64

    /// The SQL.
    var sql: StaticString { "UPDATE olm_account SET next_key_counter = ? WHERE id = 1" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
