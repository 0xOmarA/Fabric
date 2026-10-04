package import FabricCore
package import FabricStore

/// Creation of a new device's account after a sign-in produced its tokens (EI 1.8, 1.9; C29: key before
/// database). App only.
///
/// In order: the registry row at `creating(creatingKey)`; the sealing key for a new random store ID
/// (`SealingKeyCreator`, constructible only in this folder, lint L5); `creating(creatingStore)`; the store and
/// its creation transaction through `AccountStoreCreating` (DC creates `store.sqlite.creating`, EI's creation
/// transaction writes `identity_binding`, `olm_account`, `credentials` with `CredentialsRecord.create`, the
/// bootstrap checklist and its intents; DC renames it); then `active`. FabricAccount cannot reach FabricE2EE or
/// DC's schema modules (backbone G1), so the runtime supplies the store step. A crash before the store exists
/// leaves an item that protects nothing, which the next launch deletes (EI 1.7).
///
/// ```swift
/// let creation = AccountCreation(registry: registry, custodian: custodian, stores: runtimeStoreCreator)
/// let account = try await creation.create(for: session)
/// ```
package struct AccountCreation: Sendable {
    /// The registry the account row goes into.
    private let registry: AccountRegistry
    /// The only constructor of sealing keys.
    private let creator: SealingKeyCreator
    /// The runtime's store creation step.
    private let stores: any AccountStoreCreating

    /// A creation over `registry`, creating keys through `custodian` and stores through `stores`.
    package init(registry: AccountRegistry, custodian: KeyCustodian, stores: any AccountStoreCreating) {
        self.registry = registry
        creator = SealingKeyCreator(custodian: custodian)
        self.stores = stores
    }

    /// Creates the account of `session` and returns its key once the registry shows it `active`.
    package func create(for session: SignedInSession) async throws(AccountCreationFailure) -> AccountKey {
        let identifiers = try NewAccountIdentifiers.random()
        let row: RegisteredAccount
        do throws(RegistryFailure) {
            row = try await registry.create(
                NewRegistration(
                    key: identifiers.account, userId: session.userId, deviceId: session.deviceId,
                    homeserver: session.homeserver))
        } catch {
            throw .registry(error)
        }
        let key: CreatedSealingKey
        do throws(CustodyFailure) {
            key = try await creator.createSealingKey(identifiers.account, storeID: identifiers.store)
        } catch {
            throw .sealingKey(error)
        }
        let storing = try await advance(row, to: .creating(.creatingStore))
        do throws(StoreCreationFailure) {
            try await stores.createStore(
                StoreCreationRequest(account: identifiers.account, storeID: identifiers.store, session: session, sealingKey: key))
        } catch {
            throw .store(error)
        }
        _ = try await advance(storing, to: .active)
        return identifiers.account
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
}

/// The runtime's step that creates and binds a new account store (DC 2.6, EI 1.9's creation transaction).
package protocol AccountStoreCreating: Sendable {
    /// Creates the store of `request.account` with `request.storeID`, sealed under `request.sealingKey`, writes
    /// the creation transaction (credentials from `request.session.credentials`) and renames it into place.
    func createStore(_ request: StoreCreationRequest) async throws(StoreCreationFailure)
}

/// Everything the store step needs.
package struct StoreCreationRequest: Sendable {
    /// The new account.
    package let account: AccountKey
    /// The store ID the sealing key embeds; the store must be created with it.
    package let storeID: StoreID
    /// The sign-in that produced the device and its tokens.
    package let session: SignedInSession
    /// The new sealing key and its key check for `identity_binding`.
    package let sealingKey: CreatedSealingKey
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

/// Why an account could not be created. Nothing is deleted on failure: the registry row stays at the
/// `creating` step it reached, which the next launch completes or undoes (EI 1.7).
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
}

/// Why the store step failed.
package enum StoreCreationFailure: Error, Sendable, Equatable {
    /// The store could not be created or written.
    case store(StoreFailure)
    /// The creation was cancelled.
    case cancelled
}
