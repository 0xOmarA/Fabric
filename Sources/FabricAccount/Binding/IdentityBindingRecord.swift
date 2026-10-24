package import FabricCore
package import FabricStore

/// FabricAccount's side of the `identity_binding` row (EI 1.5, 1.7): the columns that bind a store to its
/// sealing key and its Mac, written once when login creates the store and read by every custody check.
///
/// FabricE2EE's `IdentityBindingStore` owns the crypto columns (watermark advances, boot session, gate); this
/// type reads the watermark only to compare it with the Keychain mirror. Reads take a `ReadTransaction`, so the
/// check runs on a reader before and without ownership.
///
/// ```swift
/// switch try IdentityBindingRecord.custody(in: snapshot) {
/// case .bound(let binding): compare(item, with: binding)
/// case .unbound: reportInterruptedCreation()
/// }
/// ```
package enum IdentityBindingRecord {
    /// The custody columns as `snapshot` shows them.
    package static func custody(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> BindingLookup {
        let rows = try snapshot.query(CustodyQuery.read, NoBindings())
        guard rows.count <= 1 else {
            throw .corruptRow(RowLocation(module: .account, column: "identity_binding.id", defect: .outOfRange))
        }
        return rows.first.map { .bound($0.binding) } ?? .unbound
    }

    /// Writes the row of a new store at watermark 0, in the boot session of its creation. A member's gate is pending, so
    /// the device bootstrap checklist confirms the server marker before the first outbound crypto (EI 1.7, 1.12); a
    /// guest's gate is confirmed from local evidence (basis `localEvidence`), since a guest has no account data to hold a
    /// marker and never creates `e2ee.confirmIdentity` (EI 1.36). Login calls it in the transaction that binds the store.
    package static func create(_ binding: NewIdentityBinding, in txn: inout WriteTransaction) throws(StoreFailure) {
        let user = try txn.intern(binding.userId)
        let gate: Int64
        let basis: GateBasis
        switch binding.gate {
        case .pendingServerMarker:
            gate = pendingGateCode
            basis = .serverMarker
        case .confirmedFromLocalEvidence:
            gate = confirmedGateCode
            basis = .localEvidence
        }
        try txn.execute(
            CreationStatement.insert,
            Parameters(
                binding.storeID.bytes, user, binding.deviceId.rawValue, binding.hostUUID.bytes, binding.keyCheck.bytes,
                binding.bootSession.bytes, gate, binding.build.value, basis),
            effect: .changes([.trust: [.account]]))
    }

    /// The code of `IdentityGateState.pending` (FabricE2EE, which FabricAccount cannot import; both sit at
    /// layer 4). The value is persisted and never renumbered.
    static let pendingGateCode: Int64 = 1
    /// The code of `IdentityGateState.confirmed`, persisted and never renumbered.
    static let confirmedGateCode: Int64 = 2
}

/// What a snapshot holds of the binding.
package enum BindingLookup: Sendable, Equatable {
    /// The row exists.
    case bound(CustodyBinding)
    /// No row: the store was never bound (an interrupted creation).
    case unbound
}

/// The custody columns of `identity_binding`.
package struct CustodyBinding: Sendable, Equatable {
    /// `store_id`, equal to `store_meta.store_id` and to the ID the Keychain item embeds.
    package let storeID: StoreID
    /// `host_uuid`: the Mac the store was created on.
    package let hostUUID: HostUUID
    /// `key_check`: the HMAC that recognises the store's key.
    package let keyCheck: KeyCheck
    /// `watermark`: the custody watermark the store has committed.
    package let watermark: CustodyWatermark

    /// A binding from its columns.
    package init(storeID: StoreID, hostUUID: HostUUID, keyCheck: KeyCheck, watermark: CustodyWatermark) {
        self.storeID = storeID
        self.hostUUID = hostUUID
        self.keyCheck = keyCheck
        self.watermark = watermark
    }
}

/// The values login binds a new store with.
package struct NewIdentityBinding: Sendable {
    /// The new store's ID.
    package let storeID: StoreID
    /// The account.
    package let userId: UserId
    /// The new device.
    package let deviceId: DeviceId
    /// This Mac.
    package let hostUUID: HostUUID
    /// The check of the key `SealingKeyCreator` just created.
    package let keyCheck: KeyCheck
    /// The boot session of the creation.
    package let bootSession: BootSessionUUID
    /// The creating build.
    package let build: BuildNumber
    /// How the identity gate starts.
    package let gate: InitialGate

    /// A member store's binding, whose gate starts pending.
    package init(
        storeID: StoreID, userId: UserId, deviceId: DeviceId, hostUUID: HostUUID, keyCheck: KeyCheck,
        bootSession: BootSessionUUID, build: BuildNumber
    ) {
        self.init(
            storeID: storeID, userId: userId, deviceId: deviceId, hostUUID: hostUUID, keyCheck: keyCheck, bootSession: bootSession,
            build: build, gate: .pendingServerMarker)
    }

    /// A binding from all its parts.
    package init(
        storeID: StoreID, userId: UserId, deviceId: DeviceId, hostUUID: HostUUID, keyCheck: KeyCheck,
        bootSession: BootSessionUUID, build: BuildNumber, gate: InitialGate
    ) {
        self.storeID = storeID
        self.userId = userId
        self.deviceId = deviceId
        self.hostUUID = hostUUID
        self.keyCheck = keyCheck
        self.bootSession = bootSession
        self.build = build
        self.gate = gate
    }
}

/// How a new store's identity gate starts (EI 1.7, 1.36).
package enum InitialGate: Sendable, Equatable {
    /// Pending until `e2ee.confirmIdentity` reads the server marker back: every full account.
    case pendingServerMarker
    /// Confirmed from local evidence: a guest, which may not read or write account data.
    case confirmedFromLocalEvidence
}

/// One row's custody columns.
private struct CustodyRow: SQLRowDecodable, Sendable {
    /// The decoded columns.
    let binding: CustodyBinding

    /// Decodes `store_id, host_uuid, key_check, watermark`; a wrong-length ID or tag, or a negative watermark,
    /// is `corruptRow`.
    init(row: borrowing RowCursor) throws(StoreFailure) {
        let rawStore = try row.blob(0)
        let rawHost = try row.blob(1)
        let rawCheck = try row.blob(2)
        let rawWatermark = try row.int64(3)
        guard let storeID = try? StoreID(bytes: rawStore) else {
            throw row.failure(0, .outOfRange)
        }
        guard let hostUUID = try? HostUUID(bytes: rawHost) else {
            throw row.failure(1, .outOfRange)
        }
        guard let keyCheck = try? KeyCheck(bytes: rawCheck) else {
            throw row.failure(2, .outOfRange)
        }
        guard let watermark = try? CustodyWatermark(stored: rawWatermark) else {
            throw row.failure(3, .outOfRange)
        }
        binding = CustodyBinding(storeID: storeID, hostUUID: hostUUID, keyCheck: keyCheck, watermark: watermark)
    }
}

/// Reads the custody columns.
private enum CustodyQuery: StoreQuery {
    /// The one row.
    case read

    /// No parameters.
    typealias Bindings = NoBindings
    /// The custody columns.
    typealias Row = CustodyRow

    /// The SQL.
    var sql: StaticString { "SELECT store_id, host_uuid, key_check, watermark FROM identity_binding WHERE id = 1" }

    /// `account`.
    var module: SchemaModuleID { .account }
}

/// Writes a new store's binding row.
private enum CreationStatement: StoreStatement {
    /// The row at watermark 0 with no first-sync instant yet.
    case insert

    /// Store ID, user, device, host, key check, boot session, gate code, build, gate basis.
    typealias Bindings = Parameters<[UInt8], UserNid, String, [UInt8], [UInt8], [UInt8], Int64, Int64, GateBasis>

    /// The SQL.
    var sql: StaticString {
        """
        INSERT INTO identity_binding
          (id, store_id, user_nid, device_id, host_uuid, key_check, watermark, watermark_commit, boot_session, gate,
           device_since, created_build, gate_basis)
        VALUES (1, ?, ?, ?, ?, ?, 0, NULL, ?, ?, NULL, ?, ?)
        """
    }

    /// `account`.
    var module: SchemaModuleID { .account }
}
