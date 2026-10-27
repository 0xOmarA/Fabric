package import FabricStore

// Persisted codes of the crypto-state columns that `CryptoState/` reads and writes (EI 1.5), plus the
// identity gate of FabricAccount's `identity_binding`, which only FabricE2EE decodes. Codes are append-only:
// a later build adds codes and never renumbers, and a reader that meets a code it does not know reports
// `corruptRow`. The codes of the other `e2ee` tables are declared by the packages whose repositories write
// them, with the values EI 1.5 lists in the DDL comments.

/// `olm_account.device_keys_state`: how far the signed device keys got towards the server (EI 1.12).
package enum Publication: Int64, PersistedCode, CaseIterable, Sendable {
    /// Not yet part of an upload.
    case unpublished = 1
    /// Part of a `/keys/upload` body that may have reached the server.
    case uploading = 2
    /// The server confirmed them.
    case published = 3
}

/// `prekey.kind`: what kind of pre-key a row holds (EI 1.13).
package enum PreKeyKind: Int64, PersistedCode, CaseIterable, Sendable {
    /// A one-time key, consumed by the first pre-key message that uses it.
    case oneTime = 1
    /// A fallback key, reusable until replaced.
    case fallback = 2
}

/// `prekey.state`: where a pre-key stands in its lifecycle (EI 1.13).
package enum PreKeyState: Int64, PersistedCode, CaseIterable, Sendable {
    /// Generated in a batch whose upload has not been issued.
    case generated = 1
    /// Part of an upload that may have reached the server.
    case uploading = 2
    /// Confirmed by the server.
    case published = 3
    /// A fallback key replaced by a newer published one; kept for late pre-key messages.
    case superseded = 4
}

/// `olm_session.origin`: who created an Olm session (EI 1.15).
package enum OlmOrigin: Int64, PersistedCode, CaseIterable, Sendable {
    /// Created here from a claimed one-time or fallback key, to send.
    case outbound = 1
    /// Created from a peer's pre-key message.
    case inbound = 2
}

/// `outbound_megolm.retirement`: whether an outbound session may still encrypt (EI 1.19).
package enum SessionRetirement: Int64, PersistedCode, CaseIterable, Sendable {
    /// Usable by `encrypt`.
    case active = 1
    /// A rotation trigger fired (including a boot-session change); `encrypt` refuses it and the next
    /// `prepareShares` replaces it.
    case retiring = 2
}

/// `outbound_megolm.shared_history` and `inbound_megolm.shared_history`: whether the session's keys may be
/// shared with users who join later (EI 1.30, S5).
package enum SharedHistory: Int64, PersistedCode, CaseIterable, Sendable {
    /// Not shareable.
    case notShared = 1
    /// Shareable through history bundles and backup.
    case shared = 2
}

/// `inbound_megolm.capability` and `inbound_megolm.provenance`: the kind of `SessionProvenance` a copy of a
/// Megolm session came with (EI 1.21); the payload of the case is `provenance_ref`.
package enum SessionProvenanceKind: Int64, PersistedCode, CaseIterable, Sendable {
    /// `m.room_key` over an Olm channel from the creating device.
    case direct = 1
    /// Created by this device.
    case ownOutbound = 2
    /// Forwarded by an own, cross-signed device in answer to a request.
    case forwarded = 3
    /// Received in a history bundle from the inviter.
    case historyBundle = 4
    /// Restored from the server-side backup.
    case backup = 5
    /// Imported from a key export file or a retired store.
    case imported = 6
}

/// `private_key.usage`: which private key a row holds (EI 1.23, 1.25, 1.27).
package enum PrivateKeyUsage: Int64, PersistedCode, CaseIterable, Sendable {
    /// The cross-signing master key.
    case master = 1
    /// The self-signing key.
    case selfSigning = 2
    /// The user-signing key.
    case userSigning = 3
    /// The backup decryption key.
    case backupDecryption = 4
}

/// `private_key.source`: how this device obtained a private key (EI 1.25).
package enum KeySource: Int64, PersistedCode, CaseIterable, Sendable {
    /// Generated on this device.
    case generatedHere = 1
    /// Read from secret storage.
    case secretStorage = 2
    /// Received from another own device through secret sharing.
    case secretShare = 3
    /// Entered by the user.
    case userEntry = 4
}

/// Whether outbound crypto may run in this boot session (EI 1.7); persisted in
/// `identity_binding.gate` of FabricAccount's `account` module.
package enum IdentityGateState: Int64, PersistedCode, CaseIterable, Sendable {
    /// The boot session changed; the server marker is not yet checked.
    case pending = 1
    /// The server marker was checked and advanced in this boot session.
    case confirmed = 2
}

/// `identity_binding.gate_basis` as FabricE2EE reads it (FabricAccount's `GateBasis`, which FabricE2EE cannot import;
/// the codes are the same and never renumbered): what the identity gate was last confirmed with (EI 1.7, 1.36).
package enum IdentityGateBasis: Int64, PersistedCode, CaseIterable, Sendable {
    /// The server's rollback marker, read back by `e2ee.confirmIdentity`.
    case serverMarker = 1
    /// Local evidence only: a guest's gate.
    case localEvidence = 2
}
