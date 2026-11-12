package import FabricCore
package import FabricStore
internal import os

/// The custody check every process runs before it reads a store with its key, and the owner runs again before
/// the lease's first crypto write (EI 1.7).
///
/// It reads the Keychain item first and the store's binding second. The owner commits a watermark to the store
/// before it mirrors that value into the Keychain, so a store read that follows a Keychain read can never be
/// behind it unless the store really is older; a `keychainAhead` comparison is acted on only after one repeat
/// of both reads, in the same order, agrees (attack R1-IC-11). The check never writes the Keychain, the store or
/// the registry: the caller records a retirement through `AccountRegistry`, and `waitingForKey` and
/// `keyMissing` keep everything as it is (C6, C29, C56, C99).
///
/// | Store | Keychain item | Host | Watermarks | Verdict |
/// |-------|---------------|------|------------|---------|
/// | absent (`ENOENT`) | any | | | `retired(.storeMissing)` |
/// | lookup failed otherwise | any | | | `undecided(.binding(.store(_)))` |
/// | present | unavailable | | | `waitingForKey` |
/// | present | absent or mismatched | | | `keyMissing` |
/// | present | matched | differs | | `retired(.copiedFromAnotherMac)` |
/// | present | matched | equal | store < Keychain twice | `retired(.rolledBack(.keychainAhead))` |
/// | present | matched | equal | store ≥ Keychain | `usable` |
///
/// ```swift
/// let custody = StoreCustody(custodian: custodian, host: HostIdentity(), bindings: StoreBindingReader(profile: .agent), root: paths)
/// switch await custody.check(account, deadline: .background) {
/// case .usable(let identity): acquire(account, mirroredAt: identity.keychainWatermark)
/// case .retired(let reason): try await registry.retire(account, reason: reason)
/// case .waitingForKey, .keyMissing, .undecided: showHealth(account)
/// }
/// ```
package struct StoreCustody: Sendable {
    /// The Keychain gateway.
    private let custodian: KeyCustodian
    /// This Mac.
    private let host: any HostIdentitySource
    /// The store's binding.
    private let bindings: any BindingSource
    /// The data root the account directories live under.
    private let root: FabricPaths

    /// A check over the given sources.
    package init(custodian: KeyCustodian, host: any HostIdentitySource, bindings: any BindingSource, root: FabricPaths) {
        self.custodian = custodian
        self.host = host
        self.bindings = bindings
        self.root = root
    }

    /// Checks `account`'s store against its Keychain item and this Mac, and publishes the key to the account's
    /// `AccountSealingKey` when the item matches the store.
    package func check(_ account: AccountKey, deadline: KeychainDeadline) async -> CustodyVerdict {
        let store = StoreLocation(root: root, account: account)
        switch FilePresence.of(store.paths.store) {
        case .present:
            break
        case .absent:
            Log.identity.notice("custody check: store missing")
            return .retired(.storeMissing)
        case .unknown(let failure):
            Log.identity.error("custody check: the store file could not be looked for; nothing is decided")
            return .undecided(.binding(.store(failure)))
        }
        let settled: SettledPass
        switch await pass(account, store: store, deadline: deadline) {
        case .decided(let verdict, let key):
            settled = SettledPass(verdict: verdict, key: key)
        case .keychainAhead:
            Log.identity.notice("custody check: keychain mirror ahead of the store; repeating both reads")
            switch await pass(account, store: store, deadline: deadline) {
            case .decided(let verdict, let key):
                settled = SettledPass(verdict: verdict, key: key)
            case .keychainAhead(let key):
                settled = SettledPass(verdict: .retired(.rolledBack(.keychainAhead)), key: .matched(key))
            }
        }
        publish(settled, for: account)
        Log.identity.notice("custody check: \(settled.verdict.caseName, privacy: .public)")
        return settled.verdict
    }

    /// One Keychain read followed by one binding read, compared.
    private func pass(_ account: AccountKey, store: StoreLocation, deadline: KeychainDeadline) async -> CustodyPass {
        let item = await custodian.readSealingItem(account, deadline: deadline)
        switch item {
        case .unavailable(let reason): return .decided(.waitingForKey(reason), key: .noMatch)
        case .absent: return .decided(.keyMissing(.itemAbsent), key: .noMatch)
        case .malformed(let defect): return .decided(.keyMissing(.mismatched(.malformed(defect))), key: .noMatch)
        case .cancelled: return .decided(.undecided(.cancelled), key: .noMatch)
        case .present: break
        }
        let binding: CustodyBinding
        switch await bindings.binding(of: store) {
        case .storeMissing: return .decided(.retired(.storeMissing), key: .noMatch)
        case .failed(let failure): return .decided(.undecided(.binding(failure)), key: .noMatch)
        case .bound(let bound): binding = bound
        }
        switch CustodyRead.compare(item, with: binding) {
        case .unavailable(let reason):
            return .decided(.waitingForKey(reason), key: .noMatch)
        case .absent:
            return .decided(.keyMissing(.itemAbsent), key: .noMatch)
        case .mismatched(let kind):
            return .decided(.keyMissing(.mismatched(kind)), key: .noMatch)
        case .cancelled:
            return .decided(.undecided(.cancelled), key: .noMatch)
        case .matched(let key, let keychainWatermark):
            return judge(binding, key: key, keychainWatermark: keychainWatermark)
        }
    }

    /// The verdict for a matched key: host first, then the watermarks.
    private func judge(_ binding: CustodyBinding, key: SealingKey, keychainWatermark: CustodyWatermark) -> CustodyPass {
        let here: HostUUID
        do {
            here = try host.hostUUID()
        } catch {
            return .decided(.undecided(.hostUnknown(error)), key: .noMatch)
        }
        guard binding.hostUUID == here else {
            return .decided(.retired(.copiedFromAnotherMac), key: .matched(key))
        }
        guard binding.watermark >= keychainWatermark else {
            return .keychainAhead(key)
        }
        let identity = BoundIdentity(
            storeID: binding.storeID, storeWatermark: binding.watermark, keychainWatermark: keychainWatermark,
            sealingKey: key, keyCheck: binding.keyCheck)
        return .decided(.usable(identity), key: .matched(key))
    }

    /// Publishes what the check learnt about the key: the key itself whenever the item matched the store (a
    /// retired store stays readable for history), the unavailability while the keychain cannot answer, and
    /// nothing otherwise, so a key already in memory is never replaced by a guess.
    private func publish(_ settled: SettledPass, for account: AccountKey) {
        let slot = custodian.sealingKey(for: account)
        switch (settled.key, settled.verdict) {
        case (.matched(let key), _): slot.publish(.available(key))
        case (.noMatch, .waitingForKey(let reason)): slot.publish(.unavailable(reason))
        case (.noMatch, .usable), (.noMatch, .retired), (.noMatch, .keyMissing), (.noMatch, .undecided): break
        }
    }
}

/// Why the custody check could not decide; nothing is written and the account is checked again later.
package enum CustodyUndecided: Sendable, Equatable {
    /// The store's binding could not be read.
    case binding(BindingReadFailure)
    /// This Mac's UUID could not be read.
    case hostUnknown(HostIdentityError)
    /// The checking task was cancelled while the Keychain read was outstanding, so there was nothing to
    /// compare; whoever needs a verdict checks again.
    case cancelled
}

extension CustodyVerdict {
    /// The case name, for logs (the payloads carry a key, the store's ID and its key check, and are never logged).
    package var caseName: String {
        switch self {
        case .usable: "usable"
        case .waitingForKey: "waitingForKey"
        case .keyMissing: "keyMissing"
        case .retired: "retired"
        case .undecided: "undecided"
        }
    }
}

/// The outcome of one pass of reads.
private enum CustodyPass {
    /// A verdict, with the key when the item matched the store.
    case decided(CustodyVerdict, key: PassKey)
    /// The Keychain mirror was ahead of the store (whose key matched); the reads are repeated once before acting.
    case keychainAhead(SealingKey)
}

/// The pass the check acts on.
private struct SettledPass {
    /// The verdict.
    let verdict: CustodyVerdict
    /// The matching key, when the item matched the store.
    let key: PassKey
}

/// Whether a pass saw a key that matches the store.
private enum PassKey {
    /// No matching key.
    case noMatch
    /// The matching key.
    case matched(SealingKey)
}
