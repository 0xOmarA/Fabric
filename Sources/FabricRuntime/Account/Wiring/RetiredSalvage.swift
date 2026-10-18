package import FabricAccount
internal import FabricCore
package import FabricE2EE
internal import FabricStore
internal import Foundation
internal import Synchronization
internal import os

/// The user's retired stores as `e2ee.salvageRetired` reads them (EI 1.11; PLAN W12.5), over FabricAccount's
/// `RetiredStores` and `StoreCustody` and FabricStore's `StoreOpening`.
///
/// The sources are `RetiredStores.salvageSources`, read from the registry before the owner's first transaction. A
/// source retired `copiedFromAnotherMac` gives its sessions only; every other one (a store this Mac created and owned)
/// gives its verified pins too. The first opening of a source in a lease runs its custody check only to obtain its key,
/// which the check publishes to the source's own `AccountSealingKey` whenever the item matches the store, a retired
/// store included; the verdict is never recorded. Its readers are `query_only` connections that never checkpoint, kept
/// for the lease, so the retired store stays byte-identical.
///
/// ```swift
/// let retired = try await RetiredStores.of(user: user, on: homeserver, in: registry, paths: paths)
/// let sources = RuntimeSalvageSources(retired: retired, environment: environment)
/// ```
package struct RuntimeSalvageSources: RetiredSalvageSources {
    /// The sources, in registry order.
    package let sources: [SalvageSource]
    /// The process's environment: custodian, host, bindings, paths, role.
    private let environment: RuntimeEnvironment
    /// The readers opened in this lease, by source.
    private let opened = OpenedSources()

    /// The salvage sources of `retired`, opened through `environment`.
    package init(retired: RetiredStores, environment: RuntimeEnvironment) {
        sources = retired.salvageSources.map { account in
            switch account.reason {
            case .copiedFromAnotherMac: SalvageSource(account: account.row.key, pins: .notCopied)
            case .rolledBack, .deviceRevoked, .storeIdentityConflict, .sealingKeyLost, .storeMissing, .replacedAtUpgrade:
                SalvageSource(account: account.row.key, pins: .copied)
            }
        }
        self.environment = environment
    }

    /// The source's readers: its custody check publishes its key, then `StoreOpening` opens `query_only` readers.
    package func open(_ source: SalvageSource) async -> SalvageSourceOpening {
        if let readers = opened.readers(of: source.account) {
            return .readers(readers)
        }
        let custody = StoreCustody(custodian: environment.custodian, host: environment.host, bindings: environment.bindings, root: environment.paths)
        switch await custody.check(source.account, deadline: .background) {
        case .usable, .retired(.copiedFromAnotherMac), .retired(.rolledBack), .retired(.deviceRevoked), .retired(.storeIdentityConflict),
            .retired(.sealingKeyLost), .retired(.replacedAtUpgrade):
            break
        case .retired(.storeMissing), .keyMissing:
            return .unreadable
        case .waitingForKey, .undecided:
            return .notNow
        }
        let store = StoreLocation(root: environment.paths, account: source.account)
        let modules: SchemaModuleSet
        do {
            modules = try AccountComposition.accountModules()
        } catch {
            return .notNow
        }
        let outcome: StoreOpenOutcome
        do throws(StoreFailure) {
            outcome = try StoreOpening.openReaders(
                store, modules: modules, connections: .forRole(.agent), profile: environment.role.connectionProfile,
                sealing: environment.custodian.sealingKey(for: source.account))
        } catch {
            Log.ownership.notice("a retired store could not be opened for salvage now: \(String(describing: error), privacy: .public)")
            return .notNow
        }
        switch outcome {
        case .readable(let readable):
            opened.keep(readable.readers, for: source.account)
            return .readers(readable.readers)
        case .readOnly(let readers, _):
            opened.keep(readers, for: source.account)
            return .readers(readers)
        case .sealingKeyUnavailable:
            return .notNow
        case .missing, .unreadable, .corrupt:
            return .unreadable
        }
    }

    /// Whether the source's `owner.lock` is held now by any process, this one included.
    package func previousOwnerMayCommit(_ source: SalvageSource) async -> Bool {
        switch RoleLock.probeOwnerLock(of: StoreLocation(root: environment.paths, account: source.account)) {
        case .free: false
        case .held, .unknown: true
        }
    }
}

/// The source readers of one lease.
private final class OpenedSources: Sendable {
    /// Readers by source.
    private let pools = Mutex<[AccountKey: ReaderPool]>([:])

    /// The readers of `account`, if opened.
    func readers(of account: AccountKey) -> ReaderPool? {
        pools.withLock { $0[account] }
    }

    /// Keeps `readers` for `account`.
    func keep(_ readers: ReaderPool, for account: AccountKey) {
        pools.withLock { $0[account] = readers }
    }
}
