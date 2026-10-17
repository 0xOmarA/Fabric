package import FabricCore
package import FabricStore

/// Where `e2ee.salvageRetired` reads the user's retired stores (EI 1.11): FabricRuntime implements it over
/// FabricAccount's `RetiredStores` and `StoreCustody` and FabricStore's `StoreOpening`, since FabricE2EE does not depend
/// on FabricAccount (backbone G1).
///
/// The sources are read from the registry before the owner's first transaction, the same read that gives
/// `retiredSessionsOffered` its devices: the retired stores of the user whose file was not found absent and whose
/// retirement left the key readable. Opening one runs its custody check only to obtain its key (published to the
/// source's own `AccountSealingKey`, never recorded) and opens `query_only` readers that never checkpoint, so the
/// retired store stays byte-identical.
///
/// ```swift
/// let job = SalvageRetiredJob(own: own, sources: runtimeSources, decryption: decryption, creator: creator)
/// switch await sources.open(source) { case .readers(let pool): read(pool); case .notNow: retryLater(); case .unreadable: recordUnreadable() }
/// ```
package protocol RetiredSalvageSources: Sendable {
    /// The retired stores of the user, in registry order.
    var sources: [SalvageSource] { get }
    /// The readers of `source`, opened with its own key, or why not.
    func open(_ source: SalvageSource) async -> SalvageSourceOpening
    /// Whether a process may still commit to `source`: its `owner.lock` cannot be taken now without blocking (a yielding
    /// owner finishing a `/sync` response, PLAN W12.5 build note d). The answer is read before the last chunk's rows,
    /// so a `false` covers everything the previous owner committed.
    func previousOwnerMayCommit(_ source: SalvageSource) async -> Bool
}

/// One retired store of the user.
package struct SalvageSource: Sendable, Hashable {
    /// The retired store's account key.
    package let account: AccountKey
    /// Whether its verified pins are this Mac's evidence.
    package let pins: SalvagedPins

    /// A source from its parts.
    package init(account: AccountKey, pins: SalvagedPins) {
        self.account = account
        self.pins = pins
    }
}

/// Whether a source's verified pins are copied (EI 1.11; owner decision 13's delegation).
package enum SalvagedPins: Sendable, Hashable {
    /// A store this Mac created and owned (retired `rolledBack`, `deviceRevoked`, `storeIdentityConflict`, or replaced
    /// at an upgrade): its pins are this account's own evidence and are copied.
    case copied
    /// A store retired `copiedFromAnotherMac`: its binding names another Mac, so its pins are that Mac's evidence and it
    /// gives its sessions only.
    case notCopied
}

/// What opening a source found.
package enum SalvageSourceOpening: Sendable {
    /// Its readers, opened with its own key.
    case readers(ReaderPool)
    /// Not now: the Keychain cannot give the key now, or the read failed; the chunk fails as transient.
    case notNow
    /// It can never be read: its item is absent or mismatched, its store answers `ENOENT`, or it opens `unreadable` or
    /// `corrupt`; the source is recorded `unreadable`.
    case unreadable
}
