internal import FabricCore
internal import FabricCrypto
internal import FabricStore

/// The provenance writes that change what a decrypted event's authenticity is computed from (EI 1.21, 1.23).
///
/// Authenticity is never stored: `TrustGraph` computes it at read time from the session's provenance, and readers
/// re-query on `trust` or `decryption` change records. A copy that authenticates a session restored from backup,
/// or a device list that resolves a pending sender evidence, therefore marks `trust` at the session owner's user
/// scope in the same transaction, so every surface showing the session's events re-reads the better provenance
/// (element-web#14323). `InboundMegolmStore.upgradeProvenance` writes the same columns as bookkeeping, which would
/// leave a shield computed from the old provenance on screen.
///
/// ```swift
/// try SessionAuthenticity.upgrade(id, to: .direct(evidence), owner: stored.sender.user, in: &txn)
/// ```
enum SessionAuthenticity {
    /// Records `provenance` as the most authentic provenance of session `id`, owned by `owner`, marking `trust` at
    /// the owner's scope (at account scope if the owner's integer is not interned, which the store never shows).
    static func upgrade(
        _ id: FabricCrypto.MegolmSessionId, to provenance: SessionProvenance, owner: UserNid, in txn: inout WriteTransaction
    ) throws(StoreFailure) {
        let scope: DirtyScope =
            switch try txn.identifier(of: owner) {
            case .interned(let user): .user(user)
            case .notInterned: .account
            }
        let stored = provenance.stored
        try txn.execute(
            AuthenticityUpdate.update, Parameters(stored.kind, stored.payload.bytes, id.value), effect: .changes([.trust: [scope]]))
    }
}

/// Sets one session's most authentic provenance.
private enum AuthenticityUpdate: StoreStatement {
    /// The update.
    case update

    /// Provenance kind, payload and session ID.
    typealias Bindings = Parameters<SessionProvenanceKind, [UInt8], String>

    /// The SQL.
    var sql: StaticString { "UPDATE inbound_megolm SET provenance = ?1, provenance_ref = ?2 WHERE session_id = ?3" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
