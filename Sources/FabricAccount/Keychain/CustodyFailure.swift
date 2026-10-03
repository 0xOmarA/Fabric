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
    /// The calling task was cancelled before the keychain answered. The call itself is never cancelled and may
    /// still complete on its item's thread, so the caller learns its effect from the next read, not from here.
    case cancelled
}

/// Why `SealingKeyMaintainer.recordWatermark` wrote nothing (EI 1.6, 1.7).
///
/// A mirror write can neither create an item nor delete one, so it gets its own failure type instead of
/// `CustodyFailure`: the cases it cannot produce (`duplicateItem`, `consentForAnotherSubject`) are not
/// representable, and `CustodyMirror` maps every case to a state of its own without a stand-in reason. The item
/// is left as it was in every case.
package enum MirrorWriteFailure: Error, Sendable, Equatable {
    /// The keychain could not answer now (locked, dialog pending past the deadline, denied, transient status);
    /// the mirror turns `unavailable` and outbound remote steps wait.
    case unavailable(Unavailability)
    /// The item is gone or no longer belongs to this store (K5); it is never rewritten, and the mirror turns
    /// `itemLost` until the custody check runs again.
    case itemLost(KeyLoss)
    /// The calling task was cancelled before the keychain answered. Nothing is known about the keychain, so the
    /// mirror keeps its state; the call itself still completes on the item's thread.
    case cancelled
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
