internal import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricE2EE
package import FabricRuntime
package import FabricStore
package import FabricUI
package import FabricWork
internal import Synchronization
internal import os

/// The security pane's actions (ES 1.8.11, EI 1.28, 1.31, 1.34) as FabricUI's `SecurityOperating`, run in the account's
/// owner as the test host's `identity` line runs them:
///
/// | Action | What runs |
/// |---|---|
/// | Set up recovery, change the recovery key, create the identity, reset the identity, turn on or reset the backup | EI's identity operation (`IdentityOperations.start` with the prepared material, in one transaction of the owner's writer), followed to its journal's end, its interactive authentication asked through the sheet |
/// | Enter the recovery key or passphrase | checked against the synced secret storage (`RecoveryValidator`), then EI's `adoptIdentity` with the key it unlocked |
/// | Export or import keys | `e2ee.exportKeys` or `e2ee.importKeys` through the lease's key transfers, waited for by ticket |
/// | Verify | a verification request through the account's verification flows (its sheet opens by itself) |
/// | Withdraw a verification, accept a changed identity | EI's `e2ee.pin` command |
///
/// The key the user entered stays in memory for the pane's later actions (turning on or resetting the backup writes the
/// new backup key under it); it is never written anywhere. Every action ends in a typed result; the pane's model bounds
/// the wait with the action's deadline.
///
/// ```swift
/// let actions = SecurityActionModel(account: key, gateway: SecurityGateway(...), stages: UIAStageModel(), time: time)
/// ```
nonisolated package struct SecurityGateway: SecurityOperating {
    /// This device.
    private let device: OwnDevice
    /// The account's owner.
    private let owner: OwnerAccess
    /// The account's UI reader pool.
    private let readers: ReaderPool
    /// Follows the operations and answers their authentication.
    private let operations: OwnerOperations
    /// The account's commands.
    private let commands: any CommandSubmitter
    /// Asks for a verification and returns its flow.
    private let verify: @Sendable (VerificationTarget) async -> VerificationRequestOutcome
    /// The default key the user entered, while the pane's process runs.
    private let entered: EnteredRecoveryKey

    /// The actions of `device`'s account over its `owner`, `readers`, `operations` and `commands`; `verify` asks for a
    /// verification through the account's flows.
    package init(
        device: OwnDevice, owner: OwnerAccess, readers: ReaderPool, operations: OwnerOperations, commands: any CommandSubmitter,
        verify: @escaping @Sendable (VerificationTarget) async -> VerificationRequestOutcome
    ) {
        self.device = device
        self.owner = owner
        self.readers = readers
        self.operations = operations
        self.commands = commands
        self.verify = verify
        entered = EnteredRecoveryKey()
    }

    /// Runs `action` to its end.
    package func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        switch action {
        case .setUpRecovery(let choice):
            return await identity(responder: responder) { () throws(OperationPreparationError) in
                try PreparedIdentityOperation.setupRecovery(Self.secret(choice))
            }
        case .changeRecoveryKey(let choice):
            return await identity(responder: responder) { () throws(OperationPreparationError) in
                try PreparedIdentityOperation.changeRecoveryKey(to: Self.secret(choice))
            }
        case .bootstrapCrossSigning:
            return await identity(responder: responder) { () throws(OperationPreparationError) in try PreparedIdentityOperation.bootstrapCrossSigning() }
        case .resetIdentity:
            return await identity(responder: responder) { () throws(OperationPreparationError) in try PreparedIdentityOperation.resetIdentity() }
        case .enableBackup:
            let key = entered.key
            return await identity(responder: responder) { () throws(OperationPreparationError) in
                try PreparedIdentityOperation.enableBackup(defaultKey: key)
            }
        case .resetBackup:
            guard consent != nil else {
                Log.ui.fault("a backup reset reached the gateway without the user's consent")
                return .failed(.internalFault)
            }
            let key = entered.key
            return await identity(responder: responder) { () throws(OperationPreparationError) in
                try PreparedIdentityOperation.resetBackup(.restoreFirst, defaultKey: key)
            }
        case .enterRecovery(let entry):
            return await enterRecovery(entry, responder: responder)
        case .exportKeys(let destination, let passphrase):
            return await exportKeys(KeyExportRequest(destination: destination, passphrase: passphrase))
        case .importKeys(let source, let passphrase):
            return await importKeys(KeyImportRequest(source: source, passphrase: passphrase))
        case .startVerification(let target):
            switch await verify(target) {
            case .started(let flow): return .completed(.verificationStarted(flow))
            case .failed(.storage(let unavailability)): return .failed(.storage(unavailability))
            case .failed(.internalFault): return .failed(.internalFault)
            case .stoppedWaiting: return .timedOut
            }
        case .withdrawVerification(let user):
            return await pin(.withdrawVerification, user: user, completion: .verificationWithdrawn)
        case .acknowledgeIdentityChange:
            return await pin(.acknowledgeChange, user: device.user, completion: .done)
        }
    }

    /// The new secret of the user's choice.
    private static func secret(_ choice: RecoverySecretChoice) -> NewRecoverySecret {
        switch choice {
        case .randomKey: .random
        case .passphrase(let passphrase): .passphrase(passphrase)
        }
    }

    /// Checks the user's recovery input against the synced secret storage and adopts the identity it opens.
    private func enterRecovery(_ entry: RecoveryEntry, responder: any UIAResponder) async -> SecurityResult {
        let input: RecoveryInput =
            switch entry {
            case .recoveryKey(let text): .recoveryKey(text)
            case .passphrase(let passphrase): .passphrase(passphrase)
            }
        let contents: SecretStorageContents
        do {
            contents = try await readers.read { snapshot throws(StoreFailure) in try SecretStorageReading.contents(in: snapshot) }.value
        } catch {
            return .failed(.storage(StoreUnavailability(error)))
        }
        let unlocked = await Self.unlock(input, against: contents)
        switch unlocked {
        case .failure(.malformed):
            return .refused(.recoveryKeyMalformed)
        case .failure(.wrongKey):
            return .refused(.recoveryInputWrong)
        case .success(let key):
            guard case .key(let defaultId) = contents.defaultKey else {
                return .refused(.recoveryNotLoaded)
            }
            guard key.keyId == defaultId else {
                return .refused(.recoverySecretsUseOtherKey)
            }
            entered.remember(key)
            let result = await identity(responder: responder) { () throws(OperationPreparationError) in PreparedIdentityOperation.adoptIdentity(key) }
            return result.succeeded ? .completed(.recoveryUnlocked) : result
        }
    }

    /// The key `input` unlocks, derived off the main actor (a passphrase costs hundreds of milliseconds, EI B1).
    @concurrent
    private static func unlock(_ input: RecoveryInput, against contents: SecretStorageContents) async -> Result<UnlockedSecretStorageKey, UnlockFailure> {
        RecoveryValidator.unlock(input, against: contents)
    }

    /// Prepares an identity operation with `prepare`, starts it in the owner and follows it to its journal's end. An
    /// authentication the sheet can never finish cancels the operation and is reported as such, not as the journal's
    /// cancelled end.
    private func identity(
        responder: any UIAResponder, _ prepare: @escaping @Sendable () throws(OperationPreparationError) -> PreparedIdentityOperation
    ) async -> SecurityResult {
        let prepared: PreparedIdentityOperation
        do {
            prepared = try await Self.prepared(prepare)
        } catch {
            return .failed(.internalFault)
        }
        guard let runtime = await owner.runtime() else {
            return .failed(.storage(.ownershipLost))
        }
        let identityOperations = IdentityOperations(kinds: runtime.kinds)
        let id = IntentID.random()
        do throws(OwnerWriteFailure) {
            try await owner.write { txn throws(StoreFailure) in
                _ = try identityOperations.start(prepared, id: id, in: &txn)
            }
        } catch {
            return Self.failure(of: error)
        }
        let followed = await operations.follow(id, responder: responder) { snapshot throws(StoreFailure) -> UIAChallenge? in
            guard case .found(let payload) = try IntentRecords.payload(of: id, as: IdentityOperationsKind.self, in: snapshot) else {
                return nil
            }
            return payload.pendingChallenge
        } answer: { reply throws(OwnerWriteFailure) in
            try await owner.write { txn throws(StoreFailure) in
                switch reply {
                case .submit(let attempt): _ = try identityOperations.provideAuthentication(attempt.auth, to: id, in: &txn)
                case .cancel: _ = try identityOperations.cancel(id, in: &txn)
                }
            }
        }
        if case .ended(.authenticationUnavailable(let impasse)) = followed {
            return .failed(.connection(.authenticationUnavailable(impasse)))
        }
        let journal: IdentityOperationStatus
        do {
            journal = try await readers.read { snapshot throws(StoreFailure) in try IdentityOperations.status(of: id, in: snapshot) }.value
        } catch {
            return .failed(.storage(StoreUnavailability(error)))
        }
        if case .ended(let end) = journal {
            guard case .succeeded = end, let key = prepared.recoveryKey else {
                return .identityOperationEnded(end)
            }
            return .completed(.recoveryKeyCreated(key))
        }
        switch followed {
        case .ended(.cancelled), .interrupted: return .cancelledByUser
        case .ended(.parked(.accountRestricted)): return .failed(.accountRestricted(await owner.currentRestriction()))
        case .ended(.succeeded), .ended(.parked): return .failed(.internalFault)
        case .ended(.failed(let reason)): return .failed(.connection(ConnectionNotice(reason)))
        case .ended(.authenticationUnavailable(let impasse)): return .failed(.connection(.authenticationUnavailable(impasse)))
        case .notOwned: return .failed(.storage(.ownershipLost))
        case .storeUnreadable(let failure): return .failed(.storage(StoreUnavailability(failure)))
        }
    }

    /// Runs `prepare` off the main actor: key generation and passphrase derivation are CPU-bound (EI 1.28 step 1).
    @concurrent
    private static func prepared(
        _ prepare: @Sendable () throws(OperationPreparationError) -> PreparedIdentityOperation
    ) async throws(OperationPreparationError) -> PreparedIdentityOperation {
        try prepare()
    }

    /// Writes the room keys into the user's file and waits for the export's outcome.
    private func exportKeys(_ request: KeyExportRequest) async -> SecurityResult {
        guard let runtime = await owner.runtime() else {
            return .failed(.storage(.ownershipLost))
        }
        let ticket = runtime.exportKeys(request)
        switch await Self.outcome(of: ticket, in: runtime.keyExports) {
        case .some(.exported(let sessions, _)): return .completed(.exported(sessions: sessions))
        case .some(.failed(.file)): return .failed(.file)
        case .some(.failed(.cipher)): return .failed(.internalFault)
        case .none: return .timedOut
        }
    }

    /// Reads the room keys of the user's file and waits for the import's outcome.
    private func importKeys(_ request: KeyImportRequest) async -> SecurityResult {
        guard let runtime = await owner.runtime() else {
            return .failed(.storage(.ownershipLost))
        }
        let ticket = runtime.importKeys(request)
        switch await Self.outcome(of: ticket, in: runtime.keyImports) {
        case .some(.imported(let counts)): return .completed(.imported(sessions: counts.imported))
        case .some(.failed(.file, _)): return .failed(.file)
        case .some(.failed(.notAnIntactExport, _)): return .refused(.keyFileRejected)
        case .some(.failed): return .failed(.internalFault)
        case .none: return .timedOut
        }
    }

    /// The outcome of `ticket` in `transfers`, once it finished; nil when the waiting task is cancelled or the lease's
    /// queue ended first.
    private static func outcome<Request: Sendable, Outcome: Sendable>(
        of ticket: KeyTransferTicket, in transfers: KeyTransfers<Request, Outcome>
    ) async -> Outcome? {
        if case .finished(let outcome) = transfers.status(of: ticket) {
            return outcome
        }
        for await completion in transfers.completions where completion.ticket == ticket {
            return completion.outcome
        }
        if case .finished(let outcome) = transfers.status(of: ticket) {
            return outcome
        }
        return nil
    }

    /// Records a pin command and answers `completion` once it is in the inbox (the owner applies it at import).
    private func pin(_ action: PinAction, user: UserId, completion: SecurityCompletion) async -> SecurityResult {
        do {
            _ = try await commands.submit(try RoomCommands.command(PinCommand(action, user: user), lane: .independent))
            return .completed(completion)
        } catch {
            Log.ui.error("a pin command could not be recorded: \(String(describing: error), privacy: .public)")
            return .failed(.storage(StoreUnavailability(error)))
        }
    }

    /// The result of a write in the owner that did not happen.
    private static func failure(of failure: OwnerWriteFailure) -> SecurityResult {
        switch failure {
        case .notOwned: .failed(.storage(.ownershipLost))
        case .store(let failure): .failed(.storage(StoreUnavailability(failure)))
        }
    }
}

/// The default key the user entered on the security pane, kept in memory only so the pane's later backup actions can
/// write the new backup key under it (EI 1.28): it is never written to any store or file.
nonisolated private final class EnteredRecoveryKey: Sendable {
    /// The key, once entered.
    private let stored = Mutex<UnlockedSecretStorageKey?>(nil)

    /// The key entered, if any.
    var key: UnlockedSecretStorageKey? {
        stored.withLock { $0 }
    }

    /// Keeps `key`.
    func remember(_ key: UnlockedSecretStorageKey) {
        stored.withLock { $0 = key }
    }
}
