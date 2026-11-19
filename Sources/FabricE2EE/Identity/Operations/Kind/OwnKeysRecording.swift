internal import FabricAPI
internal import FabricCore
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import os

/// The own cross-signing keys an identity operation read with its own `/keys/query` (EI 1.14, 1.23, 1.28), stored as the
/// device-list query stores an answer (`DeviceQueryApplication`): not when a later answer already holds the own list
/// (the operation records the list's dirty generation when it enters a check that reads the own keys, and a list whose
/// `applied_gen` is above it holds a newer answer), and with the master key compared with its pin
/// (`IdentityPins.observe`). Before, an operation stored them outside that guard and without the pin, so an older answer
/// could replace a newer one and a changed own identity was never noticed there (the audit's C-9).
///
/// The callers store after holding the operation's private keys, so a master this Mac made or adopted is pinned as
/// verified, not as a change.
///
/// ```swift
/// try OwnKeysRecording.store(keys, of: own, issuedAt: payload.facts.ownListGeneration, in: &txn)
/// ```
enum OwnKeysRecording {
    /// Stores the own keys of `keys` and observes the pin, unless a later answer holds the own list; returns whether it
    /// stored them. Without a recorded generation (a payload from before it was recorded) the keys are stored.
    @discardableResult
    static func store(_ keys: DeviceKeysQueryResult, of own: UserId, issuedAt generation: Int64?, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        let nid = try txn.intern(own)
        if let generation, let issued = try? DirtyGeneration(generation),
            try DeviceQueryApplication.isSuperseded(PendingQuery(nid: nid, user: own, generation: issued), in: txn)
        {
            Log.identity.notice("a later device-list answer holds the own keys; the operation's older read is not stored")
            return false
        }
        try CrossSigningKeys.store(
            ListedCrossSigningKeys(
                master: keys.masterKeys[own]?.validValue, selfSigning: keys.selfSigningKeys[own]?.validValue,
                userSigning: keys.userSigningKeys[own]?.validValue),
            of: own, nid: nid, in: &txn)
        _ = try IdentityPins.observe(own, nid: nid, in: &txn)
        return true
    }

    /// The own list's dirty generation now, which a check that reads the own keys records when it is entered; nil when
    /// the own user is not tracked.
    static func generation(of own: UserId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Int64? {
        guard case .interned(let nid) = try txn.lookup(own), case .found(let record) = try TrackedUserStore.user(nid, in: txn) else {
            return nil
        }
        return record.generation.value
    }
}
