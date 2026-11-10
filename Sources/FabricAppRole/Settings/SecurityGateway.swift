internal import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricE2EE
internal import FabricProtocol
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
/// | Set up recovery, change the recovery key, create the identity, reset the identity, turn the backup on or off, reset the backup | EI's identity operation (`IdentityOperations.start` with the prepared material, in one transaction of the owner's writer), followed to its journal's end, its interactive authentication asked through the sheet; a reset with the recovery key the user entered first checks it against the synced secret storage, as entering the recovery key does |
/// | Enter the recovery key or passphrase | checked against the synced secret storage (`RecoveryValidator`), then EI's `adoptIdentity` with the key it unlocked; a key that opens no secret-storage key but is the current backup version's decryption key is adopted as that (`EnteredBackupKey`, EI 1.26) |
/// | Store the held secrets, re-encrypt under the default key | the configuration verdict's repairs (EI 1.26): the entry must unlock the default key; with the other key, the secret the verdict names obtained with it first (`adoptBackupKey` for `m.megolm_backup.v1`, `adoptIdentity` otherwise), then `changeRecoveryKey(.currentDefault)` |
/// | Reset the backup accepting the loss | `resetBackup(.acceptedLoss(keysAtRisk:))` with the count a reset that ended `consentRequired` answered (`SecurityResult.consentRequired`) |
/// | Remove the other copies of a secret | `removeOtherCopies`, only with the user's consent to it |
/// | Export or import keys | `e2ee.exportKeys` or `e2ee.importKeys` through the lease's key transfers, waited for by ticket |
/// | Verify | a verification request through the account's verification flows (its sheet opens by itself) |
/// | Withdraw a verification, accept a changed identity | EI's `e2ee.pin` command |
///
/// The default key the user entered stays in memory for the pane's later actions (turning on or resetting the backup
/// writes the new backup key under it, EI 1.27), and so does what opens a default key the pane itself just made (setting
/// up or changing recovery, resetting the identity): the recovery key it showed or the passphrase the user chose, unlocked
/// against the synced secret storage the first time a backup action needs it, so a backup turned on right after setting
/// up recovery is restorable with that recovery key without asking for the key just shown. Neither is ever written
/// anywhere. Every action ends in a typed result; the pane's model bounds the wait with the action's deadline.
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
            return keepingMadeKey(
                choice,
                await identity(responder: responder) { () throws(OperationPreparationError) in
                    try PreparedIdentityOperation.setupRecovery(Self.secret(choice))
                })
        case .changeRecoveryKey(let choice):
            return keepingMadeKey(
                choice,
                await identity(responder: responder) { () throws(OperationPreparationError) in
                    try PreparedIdentityOperation.changeRecoveryKey(to: Self.secret(choice))
                })
        case .bootstrapCrossSigning:
            return await identity(responder: responder) { () throws(OperationPreparationError) in try PreparedIdentityOperation.bootstrapCrossSigning() }
        case .resetIdentity:
            return keepingMadeKey(
                .randomKey, await identity(responder: responder) { () throws(OperationPreparationError) in try PreparedIdentityOperation.resetIdentity() })
        case .enableBackup:
            let key = await defaultKey()
            return await identity(responder: responder) { () throws(OperationPreparationError) in
                try PreparedIdentityOperation.enableBackup(defaultKey: key)
            }
        case .disableBackup:
            return await identity(responder: responder) { () throws(OperationPreparationError) in PreparedIdentityOperation.disableBackup() }
        case .resetBackup(let entry):
            return await resetBackup(entry, .restoreFirst, consent: consent, responder: responder)
        case .resetBackupLosingKeys(let entry, let count):
            return await resetBackup(entry, .acceptedLoss(keysAtRisk: count), consent: consent, responder: responder)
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
        case .storeHeldSecrets(let entry):
            return await reencrypt(under: entry, obtaining: nil, responder: responder)
        case .reencryptUnderDefault(let defaultKey, let otherKey, let secret):
            return await reencrypt(under: defaultKey, obtaining: otherKey.map { ($0, secret) }, responder: responder)
        case .removeOtherCopies(let secret, let keyIds):
            guard consent?.subject == .secretStorageCopies(device.account) else {
                Log.ui.fault("removing the other copies of a secret reached the gateway without the user's consent")
                return .failed(.internalFault)
            }
            return await identity(responder: responder) { () throws(OperationPreparationError) in
                PreparedIdentityOperation.removeOtherCopies(of: secret, under: keyIds)
            }
        }
    }

    /// Resets the key backup with `consent` (the user's, at the confirmation) under the default key `entry` unlocks, or
    /// without an entry under the default key at hand (`defaultKey()`), by `rule`: restoring the old backup first, or
    /// accepting the loss of the keys the server counted. A reset that ends because the old backup holds keys this Mac
    /// could not restore answers that count (`consentRequired(keysAtRisk:)`), which the follow-up names.
    private func resetBackup(_ entry: RecoveryEntry?, _ rule: BackupResetConsent, consent: DestructiveConsent?, responder: any UIAResponder) async
        -> SecurityResult
    {
        guard consent != nil else {
            Log.ui.fault("a backup reset reached the gateway without the user's consent")
            return .failed(.internalFault)
        }
        let key: UnlockedSecretStorageKey?
        switch entry {
        case .some(let entry):
            switch await enteredDefaultKey(entry) {
            case .success(let unlocked):
                entered.remember(unlocked)
                key = unlocked
            case .failure(let end):
                return end.result
            }
        case .none:
            key = await defaultKey()
        }
        return await identity(responder: responder) { () throws(OperationPreparationError) in
            try PreparedIdentityOperation.resetBackup(rule, defaultKey: key)
        }
    }

    /// Keeps what opens the default key an operation made from `choice` once `result` says it succeeded: the passphrase
    /// the user chose, or the random key the result shows. The key entered before is no longer the default then.
    private func keepingMadeKey(_ choice: RecoverySecretChoice, _ result: SecurityResult) -> SecurityResult {
        guard result.succeeded else {
            return result
        }
        switch (choice, result) {
        case (.passphrase(let passphrase), _): entered.made(.passphrase(passphrase))
        case (.randomKey, .completed(.recoveryKeyCreated(let key?))): entered.made(.recoveryKey(key))
        case (.randomKey, _): entered.made(nil)
        }
        return result
    }

    /// The default key a backup action writes the new backup key under: the one the user entered, or the one the pane
    /// made, unlocked against the synced secret storage once it names that key as its default; nil when neither is at
    /// hand (the key storage line then offers to store the backup key, EI 1.26).
    private func defaultKey() async -> UnlockedSecretStorageKey? {
        if let key = entered.key {
            return key
        }
        guard let made = entered.madeInput, case .success(let contents) = await secretStorage(), case .key(let defaultId) = contents.defaultKey,
            case .success(let key) = await Self.unlock(made, against: contents), key.keyId == defaultId
        else {
            return nil
        }
        entered.remember(key)
        return key
    }

    /// The new secret of the user's choice.
    private static func secret(_ choice: RecoverySecretChoice) -> NewRecoverySecret {
        switch choice {
        case .randomKey: .random
        case .passphrase(let passphrase): .passphrase(passphrase)
        }
    }

    /// Checks the user's recovery input against the synced secret storage and adopts the identity it opens. Input that opens
    /// no secret-storage key (or an account without secret storage) may be the key backup's own decryption key, which the
    /// spec counts as a trusted source when the user enters it (EI 1.26 `backupUntrusted`, 1.27): it is adopted when it
    /// opens the current version.
    private func enterRecovery(_ entry: RecoveryEntry, responder: any UIAResponder) async -> SecurityResult {
        let contents: SecretStorageContents
        switch await secretStorage() {
        case .success(let read): contents = read
        case .failure(let unreadable): return unreadable.result
        }
        let unlocked = await Self.unlock(Self.input(entry), against: contents)
        switch unlocked {
        case .failure(.malformed):
            return .refused(.recoveryKeyMalformed)
        case .failure(.wrongKey):
            return await enterBackupKey(entry) ?? .refused(.recoveryInputWrong)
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

    /// Adopts the entered recovery key as the backup's decryption key when it derives the public key of the current backup
    /// version: held with source `userEntry` (never written to secret storage), the version's trust evaluated again
    /// (`keyMatchesTrustedKey`), and its restore started afresh. Nil when the entry is not such a key, no version is known,
    /// or it opens another version: the caller refuses the input as wrong.
    private func enterBackupKey(_ entry: RecoveryEntry) async -> SecurityResult? {
        guard case .recoveryKey(let text) = entry else {
            return nil
        }
        let device = device
        do throws(OwnerWriteFailure) {
            let outcome = try await owner.write { txn throws(StoreFailure) in try EnteredBackupKey.adopt(text, own: device, in: &txn) }
            switch outcome {
            case .adopted: return .completed(.backupKeyAccepted)
            case .notABackupKey, .noKnownVersion, .doesNotOpenVersion: return nil
            }
        } catch {
            return Self.failure(of: error)
        }
    }

    /// The repairs that write the held secrets under the default key (EI 1.26): the entry must unlock the default key;
    /// with `obtaining`, the key a secret this device does not hold is under and that secret, an adoption with that key
    /// obtains it first: `adoptBackupKey` for `m.megolm_backup.v1` (it reads only that secret, so an older recovery key
    /// whose cross-signing copies are gone still yields the backup key, EI 1.28 step 12 c), `adoptIdentity` otherwise.
    /// Then `changeRecoveryKey(.currentDefault)` writes every held secret under the default.
    private func reencrypt(under entry: RecoveryEntry, obtaining: (RecoveryEntry, SecretName)?, responder: any UIAResponder) async -> SecurityResult {
        let contents: SecretStorageContents
        switch await secretStorage() {
        case .success(let read): contents = read
        case .failure(let unreadable): return unreadable.result
        }
        let unlocked: UnlockedSecretStorageKey
        switch await Self.unlockDefault(entry, in: contents) {
        case .success(let key): unlocked = key
        case .failure(let end): return end.result
        }
        if let (other, secret) = obtaining {
            switch await Self.unlock(Self.input(other), against: contents) {
            case .failure(.malformed): return .refused(.recoveryKeyMalformed)
            case .failure(.wrongKey): return .refused(.recoveryInputWrong)
            case .success(let otherKey):
                let adopted = await identity(responder: responder) { () throws(OperationPreparationError) in
                    secret == .megolmBackupV1 ? PreparedIdentityOperation.adoptBackupKey(otherKey) : PreparedIdentityOperation.adoptIdentity(otherKey)
                }
                guard adopted.succeeded else {
                    return adopted
                }
            }
        }
        entered.remember(unlocked)
        return await identity(responder: responder) { () throws(OperationPreparationError) in PreparedIdentityOperation.reencryptUnderDefault(unlocked) }
    }

    /// The synced secret storage, read from the UI's readers.
    private func secretStorage() async -> Result<SecretStorageContents, EarlyEnd> {
        do {
            return .success(try await readers.read { snapshot throws(StoreFailure) in try SecretStorageReading.contents(in: snapshot) }.value)
        } catch {
            return .failure(EarlyEnd(result: .failed(.storage(StoreUnavailability(error)))))
        }
    }

    /// The default key the user's `entry` unlocks against the synced secret storage, or how the action ends when it
    /// unlocks none.
    private func enteredDefaultKey(_ entry: RecoveryEntry) async -> Result<UnlockedSecretStorageKey, EarlyEnd> {
        switch await secretStorage() {
        case .success(let contents): await Self.unlockDefault(entry, in: contents)
        case .failure(let unreadable): .failure(unreadable)
        }
    }

    /// The default key of `contents` that `entry` unlocks; refused when no default key is described, the entry is no
    /// recovery key, opens nothing, or opens another described key.
    private static func unlockDefault(_ entry: RecoveryEntry, in contents: SecretStorageContents) async -> Result<UnlockedSecretStorageKey, EarlyEnd> {
        guard case .key(let defaultId) = contents.defaultKey else {
            return .failure(EarlyEnd(result: .refused(.recoveryNotLoaded)))
        }
        switch await unlock(input(entry), against: contents) {
        case .failure(.malformed): return .failure(EarlyEnd(result: .refused(.recoveryKeyMalformed)))
        case .failure(.wrongKey): return .failure(EarlyEnd(result: .refused(.recoveryInputWrong)))
        case .success(let key) where key.keyId != defaultId: return .failure(EarlyEnd(result: .refused(.recoverySecretsUseOtherKey)))
        case .success(let key): return .success(key)
        }
    }

    /// The recovery input of `entry`.
    private static func input(_ entry: RecoveryEntry) -> RecoveryInput {
        switch entry {
        case .recoveryKey(let text): .recoveryKey(text)
        case .passphrase(let passphrase): .passphrase(passphrase)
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
            if case .consentRequired = end {
                return await consentRequired(by: id)
            }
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

    /// How a backup reset that ended `consentRequired` answers: the server's key count its journal row keeps, which a
    /// reset accepting the loss must name (EI 1.27, C73).
    private func consentRequired(by id: IntentID) async -> SecurityResult {
        let request: BackupConsentRequest
        do {
            request = try await readers.read { snapshot throws(StoreFailure) in try IdentityOperations.consentRequest(of: id, in: snapshot) }.value
        } catch {
            return .failed(.storage(StoreUnavailability(error)))
        }
        switch request {
        case .keysAtRisk(let count): return .consentRequired(keysAtRisk: count)
        case .none: return .identityOperationEnded(.consentRequired)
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

/// How an action ends before its operation starts: secret storage could not be read, or the user's entry was refused.
nonisolated private struct EarlyEnd: Error {
    /// The result.
    let result: SecurityResult
}

/// The default key the user entered on the security pane, or what opens the default key the pane made, kept in memory
/// only so the pane's later backup actions can write the new backup key under it (EI 1.27, 1.28): it is never written to
/// any store or file.
nonisolated private final class EnteredRecoveryKey: Sendable {
    /// The key, once entered or unlocked.
    private let stored = Mutex<UnlockedSecretStorageKey?>(nil)
    /// What opens the key the pane made last, until it is unlocked.
    private let madeWith = Mutex<RecoveryInput?>(nil)

    /// The key entered, if any.
    var key: UnlockedSecretStorageKey? {
        stored.withLock { $0 }
    }

    /// What opens the key the pane made, if it made one since a key was last entered.
    var madeInput: RecoveryInput? {
        madeWith.withLock { $0 }
    }

    /// Keeps `key`, the default key from now on.
    func remember(_ key: UnlockedSecretStorageKey) {
        madeWith.withLock { $0 = nil }
        stored.withLock { $0 = key }
    }

    /// The pane made a new default key, which `input` opens (nil: nothing known opens it): the key entered before is no
    /// longer the default.
    func made(_ input: RecoveryInput?) {
        stored.withLock { $0 = nil }
        madeWith.withLock { $0 = input }
    }
}
