package import FabricCore
package import FabricStore

/// What a process may do with an account's store after the custody check (EI 1.7).
///
/// One case departs from EI 1.7's four, as a refinement recorded with this package: `undecided` reports a check
/// that could not compare at all (the store's binding row is missing or unreadable, this Mac's UUID could not be
/// read, or the checking task was cancelled before the Keychain answered), which none of the other cases
/// describes; like them it writes nothing and deletes nothing.
package enum CustodyVerdict: Sendable, Equatable {
    /// Bound, current and on this Mac: readable, and writable by the owner.
    case usable(BoundIdentity)
    /// The key cannot be read now; nothing is written, and the account retries on unlock, wake, the user's
    /// "Allow access" action or the outstanding call's late answer.
    case waitingForKey(Unavailability)
    /// The key is gone; the store is kept untouched until the user chooses (never automatic).
    case keyMissing(KeyLoss)
    /// The store must never be used for crypto again; it stays readable for history and is kept.
    case retired(RetirementReason)
    /// The check could not compare; nothing is decided and nothing is written.
    case undecided(CustodyUndecided)
}

/// The store and key as the custody check found them, for the owner and the readers.
package struct BoundIdentity: Sendable, Equatable {
    /// The store's ID, equal to the one the Keychain item embeds.
    package let storeID: StoreID
    /// The store's custody watermark at the check.
    package let storeWatermark: CustodyWatermark
    /// The Keychain mirror's watermark at the check; never above `storeWatermark`.
    package let keychainWatermark: CustodyWatermark
    /// The key, published to the account's `AccountSealingKey` by the check.
    package let sealingKey: SealingKey
    /// The store's `key_check`, which the item's key matched; the mirror compares the item with it again before
    /// every rewrite, so an item overwritten mid-lease with another key is never rewritten (EI 1.6).
    package let keyCheck: KeyCheck

    /// The store the Keychain item must belong to before `CustodyMirror` rewrites its watermark.
    package var mirroredStore: MirroredStore {
        MirroredStore(storeID: storeID, keyCheck: keyCheck)
    }

    /// Compares the identity, never the key (secrets are not `Equatable`).
    package static func == (lhs: BoundIdentity, rhs: BoundIdentity) -> Bool {
        lhs.storeID == rhs.storeID && lhs.storeWatermark == rhs.storeWatermark
            && lhs.keychainWatermark == rhs.keychainWatermark && lhs.keyCheck == rhs.keyCheck
    }
}

/// How the key was lost (EI 1.6: `mismatched` is treated like `absent`, and neither is ever overwritten).
package enum KeyLoss: Sendable, Equatable {
    /// The keychain answered that no item exists.
    case itemAbsent
    /// The item exists but does not belong to this store.
    case mismatched(MismatchKind)
}

/// Why a store is retired; set in the registry, never in the store, so the store stays byte-identical (EI 1.7).
package enum RetirementReason: Sendable, Equatable {
    /// `identity_binding.host_uuid` differs from this Mac (Migration Assistant, disk clone, sync folder).
    case copiedFromAnotherMac
    /// The store's custody watermark is behind the Keychain mirror or the server marker (restored older copy).
    case rolledBack(RollbackEvidence)
    /// The server destroyed the device (`soft_logout` false, `invalid_grant`, or the device disappeared).
    case deviceRevoked(RevocationEvidence)
    /// The user chose "Sign in as a new session" from `keyMissing`.
    case sealingKeyLost
    /// The store directory is gone while the registry or the Keychain still names the account.
    case storeMissing
    /// A rollback marker for this device names another store ID.
    case storeIdentityConflict
    /// A guest that a full account on this Mac replaced (EI 1.8, 1.36): its upgrade landed on another device, or its user
    /// signed in again as a member. Written only in the compare-and-set that makes the replacing row `active`; the store
    /// is that account's old session data and a salvage source of its new store (EI 1.11).
    case replacedAtUpgrade
}

/// What showed that a store was rolled back.
package enum RollbackEvidence: Sendable, Equatable {
    /// The Keychain mirror is ahead of the store, confirmed by a second read of both (EI 1.7, R1-IC-11).
    case keychainAhead
    /// The server's rollback marker is ahead of the store (the identity gate, EI 1.7).
    case serverAhead
}

/// What showed that the server destroyed the device (EI 1.10, 1.11).
///
/// `CaseIterable` so the registry decodes a stored retirement over every case and a new case can never be
/// read back as an unknown stage.
package enum RevocationEvidence: Sendable, Equatable, CaseIterable {
    /// `M_UNKNOWN_TOKEN` with `soft_logout` false or absent, confirmed by `whoami`.
    case hardLogout
    /// The OAuth token endpoint answered `invalid_grant`.
    case invalidGrant
    /// A refresh token was presented outside the server's reuse grace window (T3).
    case refreshTokenReuse
    /// The own device is missing from the own `/keys/query` while the token is rejected.
    case deviceMissing
    /// After re-authentication the own device's keys differ or are gone (continuity check, EI 1.11).
    case keysMissingAfterReauth
}

/// The outcome of comparing an account's sealing-key item with its store's binding (EI 1.6).
package enum CustodyRead: Sendable {
    /// The item exists, embeds this store's ID and matches the store's key check.
    case matched(SealingKey, keychainWatermark: CustodyWatermark)
    /// The item exists but belongs to another store or fails the key check (K5 overwrite, copied data).
    case mismatched(MismatchKind)
    /// The keychain answered that no item exists (`errSecItemNotFound` only).
    case absent
    /// The keychain could not answer now.
    case unavailable(Unavailability)
    /// The read was abandoned because the calling task was cancelled; nothing is known about the item.
    case cancelled

    /// Compares what the keychain returned with the store's binding.
    package static func compare(_ read: SealingItemRead, with binding: CustodyBinding) -> CustodyRead {
        switch read {
        case .absent:
            return .absent
        case .unavailable(let reason):
            return .unavailable(reason)
        case .cancelled:
            return .cancelled
        case .malformed(let defect):
            return .mismatched(.malformed(defect))
        case .present(let item):
            guard item.storeID == binding.storeID else {
                return .mismatched(.otherStore)
            }
            guard KeyCheck.of(item).matches(binding.keyCheck) else {
                return .mismatched(.keyCheckFailed)
            }
            return .matched(item.sealingKey, keychainWatermark: item.watermark)
        }
    }
}
