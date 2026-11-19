package import FabricCore
package import FabricStore
internal import Foundation
internal import Synchronization
internal import os

/// Finishes or undoes every account creation an earlier process left `creating`, deciding from the creation
/// transaction's own `credentials` row (EI 1.9, PN 1.3.3; backbone 5.4). App only, and it sends no request.
///
/// It runs at every app launch, when the runtime starts and before its coordinator acquires any account
/// (`recoverInterrupted()`: no creation of an earlier process can still run then, because only the app creates
/// accounts and only the holder of `app.lock` runs as the app), and at once after a creation of this process that
/// failed without a kill (`resolve(_:)`, that creation's row only). No run touches a creation that is still running in
/// this process (another window's sign-in, a sign-in started before the runtime): `AccountCreation` registers each in
/// `live` from before its row is written until `create` returns, and every run skips those (PLAN W12.5 build note a).
///
/// The read of a row's commit point (`CreationCommitRead`) has three outcomes:
///
/// | The read | Recovery |
/// |----------|----------|
/// | committed: the store holds the `credentials` row | finished: the row becomes `active` |
/// | not committed: the account directory or the store file answers `ENOENT`, the store has no binding, or a bound store has no `credentials` row | undone: the store files (`store.sqlite.creating` leftovers included), then the item, then the row, each tolerating "already gone" |
/// | unknown: looking for, opening or querying the store failed (any error but `ENOENT`) | nothing changes; the next run decides |
///
/// Absence is read one way throughout: only `ENOENT` means absent (`FilePresence`), for the read, the undo's "already
/// gone" checks and `SealingKeyCreator.abandon`. A row at `creating(creatingKey)` is read like any other: its store
/// step never began in production, so its store answers `ENOENT` and it is undone, as EI 1.9's table says, but a store
/// that is there is never deleted unread. A row that `replaces` a guest is finished with the one compare-and-set that
/// also retires that guest while it is still a guest (`AccountRegistry.finishReplacement`, EI 1.8), whether or not the
/// guest is ever acquired again; `GuestRemoval` runs `resolve(_:)` for such a row before a guest's removal (EI 1.36).
///
/// ```swift
/// let recovery = CreationRecovery(registry: registry, custodian: custodian, paths: paths, profile: .app, live: environment.creations)
/// let report = await recovery.recoverInterrupted()   // ProcessRuntime.run() in the app role, before any acquisition
/// ```
package struct CreationRecovery: Sendable {
    /// The registry the rows are read from and resolved in.
    package let registry: AccountRegistry
    /// The Keychain custody the abandoned items are deleted through.
    package let custodian: KeyCustodian
    /// The creations running in this process.
    package let live: LiveCreations
    /// The data root of the account directories.
    private let paths: FabricPaths
    /// The connection profile of the reads.
    private let profile: ConnectionProfile

    /// A recovery over the app's registry and Keychain custody, under `paths`, skipping the creations in `live`.
    package init(registry: AccountRegistry, custodian: KeyCustodian, paths: FabricPaths, profile: ConnectionProfile, live: LiveCreations) {
        self.registry = registry
        self.custodian = custodian
        self.paths = paths
        self.profile = profile
        self.live = live
    }

    /// Resolves every row an earlier process left `creating`, skipping the creations still running in this process;
    /// a registry that cannot be read resolves nothing now.
    package func recoverInterrupted() async -> [CreationResolution] {
        await recoverInterruptedIfReadable() ?? []
    }

    /// `recoverInterrupted()`, nil when the registry could not be read, so the caller tries again.
    package func recoverInterruptedIfReadable() async -> [CreationResolution]? {
        let rows: [RegisteredAccount]
        do throws(RegistryFailure) {
            rows = try await registry.accounts()
        } catch {
            Log.identity.error("creation recovery could not read the registry: \(cases: error)")
            return nil
        }
        var resolutions: [CreationResolution] = []
        for row in rows {
            guard case .creating = row.stage else {
                continue
            }
            resolutions.append(CreationResolution(account: row.key, outcome: await resolve(row.key)))
        }
        return resolutions
    }

    /// Resolves `account`'s row if it is `creating` and its creation is not running in this process.
    package func resolve(_ account: AccountKey) async -> CreationRecoveryOutcome {
        guard !live.contains(account) else {
            return .left(.running)
        }
        let row: RegisteredAccount
        do throws(RegistryFailure) {
            guard case .found(let found) = try await registry.account(account), case .creating = found.stage else {
                return .notCreating
            }
            row = found
        } catch {
            return .failed(.registry(error))
        }
        let outcome: CreationRecoveryOutcome
        switch await CreationCommitRead.read(StoreLocation(root: paths, account: account), profile: profile) {
        case .committed:
            outcome = await finish(row)
        case .notCommitted:
            do throws(CreationUndoFailure) {
                try await undo(row)
                outcome = .undone
            } catch {
                outcome = .failed(error)
            }
        case .unknown(let failure):
            outcome = .left(.storeUnreadable(failure))
        }
        Log.identity.notice("creation recovery: \(outcome.name, privacy: .public)")
        return outcome
    }

    /// Finishes `row`, whose store holds the device's tokens: the row becomes `active` (through `creatingStore` for a row
    /// whose stage is `creatingKey`); a row that replaces a guest becomes `active` in the joint compare-and-set that
    /// retires the guest (EI 1.8). A lost race re-reads the row: one that is no longer `creating` was resolved by another
    /// writer.
    func finish(_ row: RegisteredAccount) async -> CreationRecoveryOutcome {
        var current = row
        while true {
            let next: AccountStage
            switch (current.stage, current.replaces) {
            case (.creating(.creatingKey), _): next = .creating(.creatingStore)
            case (.creating(.creatingStore), .original): next = .active
            case (.creating(.creatingStore), .replacing):
                switch await finishReplacement(current) {
                case .done(let outcome): return outcome
                case .reread(let latest): current = latest
                }
                continue
            case (.active, _), (.softLoggedOut, _), (.retired, _), (.loggingOut, _), (.unknown, _): return .notCreating
            }
            do throws(RegistryFailure) {
                switch try await registry.transition(current.key, from: current.sequence, to: next) {
                case .applied(let updated):
                    guard case .active = updated.stage else {
                        current = updated
                        continue
                    }
                    return .finished
                case .lostRace(let latest):
                    current = latest
                }
            } catch {
                return .failed(.registry(error))
            }
        }
    }

    /// The joint compare-and-set of a committed row that replaces a guest.
    private func finishReplacement(_ row: RegisteredAccount) async -> ReplacementStep {
        do throws(RegistryFailure) {
            switch try await registry.finishReplacement(row) {
            case .applied: return .done(.finished)
            case .lostRace(let latest): return .reread(latest)
            }
        } catch {
            return .done(.failed(.registry(error)))
        }
    }

    /// The undo of `row`'s creation, which never committed: its account directory (store files, the
    /// `store.sqlite.creating` leftovers and the empty staging folders), then its sealing-key item, then its row. Each
    /// step tolerates "already gone" (`ENOENT`, `errSecItemNotFound`, a row already removed), so a kill or a failed step
    /// repeats the undo from where it stopped.
    func undo(_ row: RegisteredAccount) async throws(CreationUndoFailure) {
        let directory = paths.account(row.key).directory
        switch FilePresence.of(directory) {
        case .absent:
            break
        case .unknown(let failure):
            throw .storeFiles(failure)
        case .present:
            do {
                try FileManager.default.removeItem(at: directory)
            } catch {
                guard case .absent = FilePresence.of(directory) else {
                    throw .storeFiles(.io(code: Self.removalCode))
                }
            }
        }
        do throws(CustodyFailure) {
            try await SealingKeyCreator(custodian: custodian).abandon(row.key)
        } catch {
            throw .sealingKey(error)
        }
        var current = row
        while true {
            let removal: RemovalOutcome
            do throws(RegistryFailure) {
                removal = try await registry.remove(current.key, expected: current.sequence)
            } catch {
                if case .accountNotFound = error {
                    return
                }
                throw .registry(error)
            }
            switch removal {
            case .removed:
                return
            case .lostRace(let latest):
                guard case .creating = latest.stage else {
                    throw .lostRace(latest.stage)
                }
                current = latest
            }
        }
    }

    /// `SQLITE_IOERR_DELETE`, the code SQLite's own VFS reports for a deletion that failed.
    private static let removalCode: Int32 = 2570
}

/// Where one joint compare-and-set of a recovery left the row.
private enum ReplacementStep {
    /// The recovery of the row is decided.
    case done(CreationRecoveryOutcome)
    /// The row moved; decide again from its current state.
    case reread(RegisteredAccount)
}

/// The account creations running in this process (EI 1.9; PLAN W12.5 build note a): `AccountCreation` adds each from
/// before its registry row is written until `create` returns, and no `CreationRecovery` run touches one of them. One
/// set per process, shared by every copy of the runtime environment.
package final class LiveCreations: Sendable {
    /// The accounts being created.
    private let accounts = Mutex<Set<AccountKey>>([])

    /// An empty set.
    package init() {}

    /// Whether `account`'s creation is running in this process.
    package func contains(_ account: AccountKey) -> Bool {
        accounts.withLock { $0.contains(account) }
    }

    /// `account`'s creation starts.
    func begin(_ account: AccountKey) {
        _ = accounts.withLock { $0.insert(account) }
    }

    /// `account`'s creation returned.
    func end(_ account: AccountKey) {
        _ = accounts.withLock { $0.remove(account) }
    }

    /// Runs `body` as a creation of `account` that is not `AccountCreation`'s (the test host's provisioning, which writes
    /// a store and then its row), so no recovery run of this process touches it meanwhile.
    package func whileCreating<Result, Failure: Error>(
        _ account: AccountKey, _ body: () async throws(Failure) -> Result
    ) async throws(Failure) -> Result {
        begin(account)
        defer { end(account) }
        return try await body()
    }
}

/// One row a recovery run resolved.
package struct CreationResolution: Sendable, Equatable {
    /// The account.
    package let account: AccountKey
    /// What became of it.
    package let outcome: CreationRecoveryOutcome

    /// A resolution from its parts.
    package init(account: AccountKey, outcome: CreationRecoveryOutcome) {
        self.account = account
        self.outcome = outcome
    }
}

/// What a recovery did with one row.
package enum CreationRecoveryOutcome: Sendable, Equatable {
    /// The creation transaction had committed: the row is `active`.
    case finished
    /// It had not: the store files, the item and the row are gone.
    case undone
    /// The row stays `creating` for now.
    case left(CreationLeftReason)
    /// The row is not `creating` (any more), or not in the registry.
    case notCreating
    /// A step of the finish or the undo failed; the next run repeats it from where it stopped.
    case failed(CreationUndoFailure)

    /// The case name, for logs.
    var name: String {
        switch self {
        case .finished: "finished"
        case .undone: "undone"
        case .left(.running): "left: running in this process"
        case .left(.storeUnreadable): "left: the store could not be read"
        case .notCreating: "not creating"
        case .failed: "failed; repeated at the next run"
        }
    }
}

/// Why a recovery left a row `creating`.
package enum CreationLeftReason: Sendable, Equatable {
    /// Its creation is running in this process.
    case running
    /// Looking for, opening or querying its store failed: it may hold the tokens, so it is neither finished nor
    /// undone (EI 1.9's "unknown").
    case storeUnreadable(StoreFailure)
}

/// Why a step of a recovery failed.
package enum CreationUndoFailure: Error, Sendable, Equatable {
    /// The store files could not be looked for or deleted.
    case storeFiles(StoreFailure)
    /// The sealing-key item could not be deleted now.
    case sealingKey(CustodyFailure)
    /// The registry failed.
    case registry(RegistryFailure)
    /// Another writer moved the row out of `creating` meanwhile; it now shows this stage.
    case lostRace(AccountStage)
}

/// The read of a creation's commit point (EI 1.9): whether its store holds the `credentials` row, through a read-only
/// connection without the key, as the custody check reads the binding.
enum CreationCommitRead: Sendable, Equatable {
    /// The `credentials` row exists.
    case committed
    /// The creation transaction never committed.
    case notCommitted(CreationLeftover)
    /// The store could not be looked for, opened or queried.
    case unknown(StoreFailure)

    /// What `store` shows now.
    static func read(_ store: StoreLocation, profile: ConnectionProfile) async -> CreationCommitRead {
        switch FilePresence.of(store.paths.directory) {
        case .present: break
        case .absent: return .notCommitted(.noStore)
        case .unknown(let failure): return .unknown(failure)
        }
        switch FilePresence.of(store.paths.store) {
        case .present: break
        case .absent: return .notCommitted(.noStore)
        case .unknown(let failure): return .unknown(failure)
        }
        do throws(StoreFailure) {
            let pool = try ReaderPool(store: store, connections: .forRole(.agent), profile: profile, sealing: NoSealingKey())
            return try await pool.read { snapshot throws(StoreFailure) -> CreationCommitRead in
                switch try CredentialsRecord.exists(in: snapshot) {
                case .written:
                    return .committed
                case .notWritten:
                    switch try IdentityBindingRecord.custody(in: snapshot) {
                    case .bound: return .notCommitted(.boundWithoutCredentials)
                    case .unbound: return .notCommitted(.unbound)
                    }
                }
            }.value
        } catch {
            return .unknown(error)
        }
    }
}

/// How far a creation that never committed got.
enum CreationLeftover: Sendable, Equatable {
    /// No store file (the directory or the file answers `ENOENT`).
    case noStore
    /// A store without its binding.
    case unbound
    /// A bound store without the `credentials` row.
    case boundWithoutCredentials
}
