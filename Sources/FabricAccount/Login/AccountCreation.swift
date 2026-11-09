package import FabricCore
package import FabricStore

/// Creation of a new device's account after a sign-in produced its tokens (EI 1.8, 1.9; C29: key before
/// database). App only.
///
/// In production's order (EI 1.9's steps, checked against the code): the registry row at `creating(creatingKey)`; the
/// sealing key for a new random store ID (`SealingKeyCreator`, constructible only in this folder, lint L5);
/// `creating(creatingStore)`; the store step through `AccountStoreCreating` (DC creates `store.sqlite.creating` and
/// renames it into place, then one transaction writes `identity_binding`, EI's custody check publishes the key, and the
/// creation transaction writes `olm_account`, the sealed `credentials` and the bootstrap checklist); then `active`.
/// FabricAccount cannot reach FabricE2EE or DC's schema modules (backbone G1), so the runtime supplies the store step.
///
/// The creation takes an `AccountGrant` (EI 1.9, 1.36): a guest's row is written with access `guest`, and a row that
/// replaces a guest (`replacingGuest`) records that guest in `replaces` and, in place of the last step, becomes `active` in
/// the one compare-and-set that retires the guest (`AccountRegistry.finishReplacement`, EI 1.8).
///
/// The creation transaction is the one commit point: before it the store holds no token, after it only the registry's
/// `active` remains. The creation is registered in the process's `LiveCreations` from before its row is written until
/// `create` returns, so no `CreationRecovery` run of this process touches it while it runs (PLAN W12.5 build note a).
/// A creation that fails without a kill is resolved at once by `CreationRecovery`, for its own row only: finished when
/// its creation transaction committed (then `create` returns the account), undone otherwise, and left for the next run
/// when its store cannot be read. A kill leaves the row for the next launch's recovery. The crash points
/// `creation.afterRow` and `creation.afterKey` are reached here, the store step's after its own steps.
///
/// ```swift
/// let creation = AccountCreation(registry: registry, custodian: custodian, stores: runtimeStoreCreator, recovery: recovery)
/// let account = try await creation.create(for: .member(session))
/// ```
package struct AccountCreation: Sendable {
    /// The registry the account row goes into.
    private let registry: AccountRegistry
    /// The only constructor of sealing keys.
    private let creator: SealingKeyCreator
    /// The runtime's store creation step.
    private let stores: any AccountStoreCreating
    /// The recovery that resolves a failed creation and keeps the live ones from every run.
    private let recovery: CreationRecovery

    /// A creation over `recovery`'s registry and Keychain custody, creating stores through `stores`.
    package init(stores: any AccountStoreCreating, recovery: CreationRecovery) {
        registry = recovery.registry
        creator = SealingKeyCreator(custodian: recovery.custodian)
        self.stores = stores
        self.recovery = recovery
    }

    /// Creates the account of `grant` and returns its key once the registry shows it `active`.
    package func create(for grant: AccountGrant) async throws(AccountCreationFailure) -> AccountKey {
        let identifiers = try NewAccountIdentifiers.random()
        let account = identifiers.account
        recovery.live.begin(account)
        let attempt: CreationAttemptResult
        do {
            try await steps(of: grant, identifiers: identifiers)
            attempt = .created
        } catch {
            attempt = .failed(error)
        }
        recovery.live.end(account)
        switch attempt {
        case .created:
            return account
        case .failed(let failure):
            return try await resolve(account, after: failure)
        }
    }

    /// Undoes the creation of `row`, which `CreationRecovery` found never committed: its store files, then its item, then
    /// its row, each tolerating "already gone" (EI 1.9; backbone 5.4).
    package func undo(_ row: RegisteredAccount) async throws(CreationUndoFailure) {
        try await recovery.undo(row)
    }

    /// The creation's steps in production's order, through `active` (for a row that replaces a guest, the joint
    /// compare-and-set).
    private func steps(of grant: AccountGrant, identifiers: NewAccountIdentifiers) async throws(AccountCreationFailure) {
        let row: RegisteredAccount
        do throws(RegistryFailure) {
            row = try await registry.create(
                NewRegistration(
                    key: identifiers.account, userId: grant.userId, deviceId: grant.deviceId, homeserver: grant.homeserver,
                    access: grant.access, replaces: grant.replaces, signIn: grant.signIn))
        } catch {
            throw .registry(error)
        }
        try Self.reach("creation.afterRow")
        let key: CreatedSealingKey
        do throws(CustodyFailure) {
            key = try await creator.createSealingKey(identifiers.account, storeID: identifiers.store)
        } catch {
            throw .sealingKey(error)
        }
        try Self.reach("creation.afterKey")
        let storing = try await advance(row, to: .creating(.creatingStore))
        do throws(StoreCreationFailure) {
            try await stores.createStore(
                StoreCreationRequest(account: identifiers.account, storeID: identifiers.store, grant: grant, sealingKey: key))
        } catch {
            throw .store(error)
        }
        switch grant.replaces {
        case .original:
            _ = try await advance(storing, to: .active)
        case .replacing:
            try await finishReplacement(storing)
        }
    }

    /// The joint compare-and-set that makes `row` `active` and retires the guest it replaces (EI 1.8).
    private func finishReplacement(_ row: RegisteredAccount) async throws(AccountCreationFailure) {
        let outcome: ReplacementOutcome
        do throws(RegistryFailure) {
            outcome = try await registry.finishReplacement(row)
        } catch {
            throw .registry(error)
        }
        switch outcome {
        case .applied: return
        case .lostRace(let current): throw .lostRace(current.stage)
        }
    }

    /// A failed creation resolved at once for its own row (EI 1.9): the account when recovery finished it, the
    /// failure otherwise.
    private func resolve(_ account: AccountKey, after failure: AccountCreationFailure) async throws(AccountCreationFailure) -> AccountKey {
        switch await recovery.resolve(account) {
        case .finished:
            return account
        case .undone, .left, .notCreating, .failed:
            throw failure
        }
    }

    /// Moves `row` to `stage`.
    private func advance(_ row: RegisteredAccount, to stage: AccountStage) async throws(AccountCreationFailure) -> RegisteredAccount {
        let outcome: TransitionOutcome
        do throws(RegistryFailure) {
            outcome = try await registry.transition(row.key, from: row.sequence, to: stage)
        } catch {
            throw .registry(error)
        }
        switch outcome {
        case .applied(let updated): return updated
        case .lostRace(let current): throw .lostRace(current.stage)
        }
    }

    /// Reaches the creation's crash point `name`; an armed `fail` rule fails the creation there.
    private static func reach(_ name: String) throws(AccountCreationFailure) {
        if CrashPoint(name).reach() == .fail {
            throw .injected(name)
        }
    }
}

/// The runtime's step that creates and binds a new account store (DC 2.6, EI 1.9's creation transaction).
///
/// In production's order: the store file created under `store.sqlite.creating` and renamed into place
/// (`creation.afterStoreFile`), one transaction writing `identity_binding` (`creation.afterBinding`), EI's custody check
/// publishing the key, and the creation transaction writing the Olm account, the sealed credentials and the bootstrap
/// checklist (`creation.afterCreationTransaction`). The store exists before it holds a token, so only the creation
/// transaction's own `credentials` row says that it committed (EI 1.9).
package protocol AccountStoreCreating: Sendable {
    /// Creates the store of `request.account` with `request.storeID`, sealed under `request.sealingKey`, writes the
    /// binding and then the creation transaction (credentials from `request.grant.credentials`).
    func createStore(_ request: StoreCreationRequest) async throws(StoreCreationFailure)
}

/// Everything the store step needs.
package struct StoreCreationRequest: Sendable {
    /// The new account.
    package let account: AccountKey
    /// The store ID the sealing key embeds; the store must be created with it.
    package let storeID: StoreID
    /// The sign-in that produced the device and its tokens, with what the account's access asks of the store.
    package let grant: AccountGrant
    /// The new sealing key and its key check for `identity_binding`.
    package let sealingKey: CreatedSealingKey

    /// A request from its parts.
    package init(account: AccountKey, storeID: StoreID, grant: AccountGrant, sealingKey: CreatedSealingKey) {
        self.account = account
        self.storeID = storeID
        self.grant = grant
        self.sealingKey = sealingKey
    }
}

/// How the creation's steps ended, before the live registration ends.
private enum CreationAttemptResult {
    /// Every step ran.
    case created
    /// A step failed.
    case failed(AccountCreationFailure)
}

/// The random identifiers of a new account.
private struct NewAccountIdentifiers {
    /// The account key: 32 lower-case hex digits.
    let account: AccountKey
    /// The store ID: 16 bytes.
    let store: StoreID

    /// Fresh identifiers from the system generator.
    static func random() throws(AccountCreationFailure) -> NewAccountIdentifiers {
        var generator = SystemRandomNumberGenerator()
        let keyBytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let storeBytes = (0..<16).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
        let hex = keyBytes.map { ($0 < 16 ? "0" : "") + String($0, radix: 16) }.joined()
        do {
            return NewAccountIdentifiers(account: try AccountKey(hex), store: try StoreID(bytes: storeBytes))
        } catch {
            throw .identifiers
        }
    }
}

/// Why an account could not be created. Nothing is deleted on failure before `CreationRecovery` reads the creation's
/// commit point: the failed creation's row is then finished, undone or left for the next launch (EI 1.9).
package enum AccountCreationFailure: Error, Sendable, Equatable {
    /// Fresh identifiers did not validate.
    case identifiers
    /// The registry refused or failed.
    case registry(RegistryFailure)
    /// Another writer moved the row first; it now shows this stage.
    case lostRace(AccountStage)
    /// The sealing key could not be created.
    case sealingKey(CustodyFailure)
    /// The store step failed.
    case store(StoreCreationFailure)
    /// A debug build's armed crash point failed the creation at this point (backbone 11).
    case injected(String)
}

/// Why the store step failed.
package enum StoreCreationFailure: Error, Sendable, Equatable {
    /// The store could not be created or written.
    case store(StoreFailure)
    /// The creation was cancelled.
    case cancelled
}
