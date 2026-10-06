import FabricCore
import FabricCrypto
import FabricE2EE
import FabricStore

/// Inbound sessions planted in a device's store through the inbound merge, as if this device had created them:
/// the sessions a backup uploads, exports carry and bundles share.
enum SessionSeeds {
    /// Plants `count` sessions of `room` created by `device`, `shared` deciding their shared-history flag, in
    /// transactions of at most 500; returns their IDs in creation order.
    @discardableResult
    static func plant(_ count: Int, in room: RoomId, on device: BackupDevice, shared: SharedHistory = .shared) async throws -> [String] {
        try await plant(
            count, in: room, store: device.store, own: device.own, keys: try await device.keys(), decryption: device.ingest.decryption,
            shared: shared)
    }

    /// The identity and signing keys of the Olm account `store` holds.
    static func ownKeys(in store: E2EEStore) async throws -> DeviceKeyPair {
        try await store.read { txn throws(StoreFailure) in
            guard case .found(let account) = try OlmAccountStore.account(in: txn) else {
                throw StoreFailure.constraint(ConstraintName(kind: .storeInvariant, detail: "no account"))
            }
            return DeviceKeyPair(curve25519: account.secrets.identityKey.publicKey, ed25519: account.secrets.signingKey.publicKey)
        }
    }

    /// Plants `count` sessions of `room` created by the device `own` with `keys`, into `store` through
    /// `decryption`.
    @discardableResult
    static func plant(
        _ count: Int, in room: RoomId, store: E2EEStore, own: OwnDevice, keys: DeviceKeyPair, decryption: DecryptionService,
        shared: SharedHistory = .shared
    ) async throws -> [String] {
        var ids: [String] = []
        var remaining = count
        while remaining > 0 {
            let batch = min(remaining, 500)
            let states = try (0..<batch).map { _ in Megolm.inbound(fromOutbound: try Megolm.newOutbound()) }
            ids += states.map(\.sessionId.value)
            try await store.write { txn throws(StoreFailure) in
                let sender = InboundSender(curve: keys.curve25519, user: try txn.intern(own.user), claimedEd25519: keys.ed25519)
                let roomNid = try txn.intern(room)
                let copies = states.map {
                    InboundCopy(state: $0, room: roomNid, sender: sender, provenance: .ownOutbound, sharedHistory: shared)
                }
                _ = try decryption.deliver(copies, in: &txn)
            }
            remaining -= batch
        }
        return ids
    }
}
