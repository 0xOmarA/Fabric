package import FabricCore

/// Why a Keychain write of the custody layer did not happen (EI 1.6). Every case leaves the item as it was:
/// nothing here overwrites, repairs or deletes on its own.
package enum CustodyFailure: Error, Sendable, Equatable {
    /// The keychain could not answer now (locked, dialog pending past the deadline, denied, transient status).
    case unavailable(Unavailability)
    /// The keychain answered that the account has no sealing-key item.
    case itemAbsent
    /// The item exists but does not belong to this store or is not an item of a known layout; it is never
    /// overwritten (K5).
    case itemMismatched(MismatchKind)
    /// `createSealingKey` found an existing item and replaced nothing (C6, C29).
    case duplicateItem
    /// The consent passed to a deletion names something other than this account.
    case consentForAnotherSubject
}

/// How an existing sealing-key item fails to belong to a store (EI 1.6: a foreign overwrite or copied data).
package enum MismatchKind: Sendable, Hashable {
    /// The item embeds another store's ID.
    case otherStore
    /// The item names this store but its key fails the store's key check.
    case keyCheckFailed
    /// The value is not an item of a layout this build knows.
    case malformed(MalformedItem)
}
