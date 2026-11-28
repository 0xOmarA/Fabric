internal import FabricAPI
package import FabricAccount
package import FabricCore
package import FabricE2EE
internal import FabricPresentation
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
/// writes the new backup key under it, EI 1.27), and so does the default key the pane itself just made (setting up or
/// changing recovery, resetting the identity): the new key with the key ID the prepared operation chose, kept once the
/// operation succeeded, so a backup turned on right after is restorable with the recovery key just shown or the
/// passphrase just chosen without asking for it, even before sync brings the new default back. Only the derived key is
/// kept, never the passphrase, and it is never written anywhere; a backup operation still checks it against the server's
/// default first (`concurrentRecoveryKeyChange` when another device changed it). Every action ends in a typed result;
/// the pane's model bounds the wait with the action's deadline.
///
/// ```swift
/// let actions = SecurityActionModel(account: key, gateway: SecurityGateway(...), stages: UIAStageModel(time: time), time: time)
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
    /// The account's UI feed, whose commits a wait for the identity reads after.
    private let feed: ChangeFeed
    /// The clock that bounds that wait.
    private let clock: OpenedClock
    /// The activity the wait's two children are tracked in.
    private let activity: Activity

    /// How long Set Up Recovery and Create Identity wait for this Mac's cross-signing identity before they give up
    /// (`identityStillPublishing`), well inside the actions' own deadline of 120 seconds: the bound Settings' This Mac
    /// row keeps to as well (`IdentityOperations.publishingWait`).
    package static let identityWait = IdentityOperations.publishingWait

    /// The actions of `device`'s account over its `owner`, `readers`, `operations` and `commands`; `verify` asks for a
    /// verification through the account's flows.
    package init(
        device: OwnDevice, owner: OwnerAccess, readers: ReaderPool, operations: OwnerOperations, commands: any CommandSubmitter,
        feed: ChangeFeed, time: TimeSource, verify: @escaping @Sendable (VerificationTarget) async -> VerificationRequestOutcome
    ) {
        self.device = device
        self.owner = owner
        self.readers = readers
        self.operations = operations
        self.commands = commands
        self.verify = verify
        entered = EnteredRecoveryKey()
        self.feed = feed
        clock = .continuous(of: time)
        activity = time.activity
    }

    /// Runs `action` to its end.
    package func perform(_ action: SecurityAction, consent: DestructiveConsent?, responder: any UIAResponder) async -> SecurityResult {
        switch action {
        case .setUpRecovery(let choice):
            if let refusal = await awaitIdentity() {
                return refusal
            }
            return await keepingMadeKey(responder: responder) { () throws(OperationPreparationError) in
                try PreparedIdentityOperation.setupRecovery(Self.secret(choice))
            }
        case .changeRecoveryKey(let choice):
            return await keepingMadeKey(responder: responder) { () throws(OperationPreparationError) in
                try PreparedIdentityOperation.changeRecoveryKey(to: Self.secret(choice))
            }
        case .bootstrapCrossSigning:
            if let waiting = await identityWaitingForAuthentication() {
                // The silent setup after sign-in waits for the password or single sign-on the server asked for before
                // its first upload: this press answers it, and the setup goes on, rather than waiting for it and giving up.
                Log.identity.info("create identity answers the authentication the identity setup waits for")
                return await follow(waiting, prepared: nil, responder: responder)
            }
            if let settled = await identityBeforeBootstrap(responder: responder) {
                return settled
            }
            return await identity(responder: responder) { () throws(OperationPreparationError) in try PreparedIdentityOperation.bootstrapCrossSigning() }
        case .resetIdentity:
            return await keepingMadeKey(responder: responder) { () throws(OperationPreparationError) in try PreparedIdentityOperation.resetIdentity() }
        case .enableBackup:
            let key = entered.key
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
            case .refused(.noVerifierAvailable): return .refused(.noVerifierAvailable)
            case .refused(.peerDeviceUnknown): return .refused(.peerUnknown)
            case .refused(let failure):
                Log.verification.notice("a verification start was refused: \(cases: failure)")
                return .failed(.internalFault)
            }
        case .withdrawVerification(let user):
            return await pin(.withdrawVerification, user: user, completion: .verificationWithdrawn)
        case .acknowledgeIdentityChange:
            return await pin(.acknowledgeChange, user: device.user, completion: .done)
        case .storeHeldSecrets(let entry):
            return await reencrypt(under: entry, obtaining: nil, responder: responder)
        case .reencryptUnderDefault(let defaultKey, let otherKey, let secret):
            return await reencrypt(under: defaultKey, obtaining: otherKey.map { ($0, secret) }, responder: responder)
        case .showKeptRecoveryKey:
            return await keptRecoveryKey()
        case .confirmRecoveryKeySaved(let key):
            return await confirmRecoveryKeySaved(key)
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
    /// without an entry under the default key the pane holds (entered or made, if any), by `rule`: restoring the old backup first, or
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
            key = entered.key
        }
        return await identity(responder: responder) { () throws(OperationPreparationError) in
            try PreparedIdentityOperation.resetBackup(rule, defaultKey: key)
        }
    }

    /// Runs an operation that makes a new default key (`prepare` derives or generates it, with its key ID) and keeps that
    /// key once the operation succeeded, in place of the key entered or made before: a later backup action writes the new
    /// backup key under it at once, without waiting for sync to bring the new default (EI 1.27, 1.28). A backup action with
    /// no key at hand runs without one; the key storage line then offers to store the backup key (EI 1.26).
    private func keepingMadeKey(
        responder: any UIAResponder, _ prepare: @escaping @Sendable () throws(OperationPreparationError) -> PreparedIdentityOperation
    ) async -> SecurityResult {
        let prepared: PreparedIdentityOperation
        do {
            prepared = try await Self.prepared(prepare)
        } catch {
            return .failed(.internalFault)
        }
        let result = await run(prepared, responder: responder)
        if result.succeeded {
            entered.remember(prepared.madeKey)
        }
        return result
    }

    /// The recovery key this Mac made and keeps until the person confirms they saved it, when it still opens the current
    /// default key.
    private func keptRecoveryKey() async -> SecurityResult {
        let kept: KeptRecoveryKey
        do {
            kept = try await readers.read { snapshot throws(StoreFailure) in try IdentityOperations.keptRecoveryKey(in: snapshot) }.value
        } catch {
            return .failed(.storage(StoreUnavailability(error)))
        }
        switch kept {
        case .none: return .refused(.noKeptRecoveryKey)
        case .awaitingConfirmation(let key): return .completed(.keptRecoveryKey(key))
        }
    }

    /// Forgets the kept recovery key `key` once the person confirmed they saved it. A key no longer kept (confirmed
    /// already, or replaced by a newer one) leaves everything as it is: the newer key stays kept until it is confirmed.
    private func confirmRecoveryKeySaved(_ key: RecoveryKeyText) async -> SecurityResult {
        guard let runtime = await owner.runtime() else {
            return .failed(.storage(.ownershipLost))
        }
        let identityOperations = IdentityOperations(kinds: runtime.kinds)
        do throws(OwnerWriteFailure) {
            try await owner.write { txn throws(StoreFailure) in
                _ = try identityOperations.confirmKeptRecoveryKey(key, in: &txn)
            }
        } catch {
            return Self.failure(of: error)
        }
        return .completed(.recoveryKeyConfirmed)
    }

    /// Waits until this Mac can write secret storage, as Set Up Recovery must (`SecretStorageReadiness`): right after a new
    /// account's sign-in, first run offers Keep Your Messages Safe while the silent bootstrap is still publishing the
    /// identity whose keys recovery protects, and an operation started then would end `crossSigningKeysNotHeld` at once.
    /// The wait reads the store now and after every commit; it ends as soon as the keys are held and published, or when
    /// the account has an identity this Mac does not hold (waiting cannot change that, and the operation then says to
    /// verify this Mac). After `identityWait` it gives up with `identityStillPublishing`, having changed nothing. Nil
    /// means go on.
    private func awaitIdentity() async -> SecurityResult? {
        let readers = readers
        let device = device
        let feed = feed
        let clock = clock
        let read: @Sendable () async -> SecretStorageReadiness? = {
            try? await readers.read { snapshot throws(StoreFailure) in try SecretStorageReadiness.of(device, in: snapshot) }.value
        }
        guard await read() == .waitingForIdentity else {
            return nil
        }
        Log.identity.info("set up recovery waits for this Mac's cross-signing identity to be published")
        let outcome = await withTrackedTaskGroup(in: activity, of: IdentityWait.self) { group -> IdentityWait in
            group.addTask("recovery.identityPublished") {
                let ready = await CommitWait.until(feed: feed) { () async -> Bool? in
                    switch await read() {
                    case .ready?, .identityNotHeld?: true
                    case .waitingForIdentity?, nil: nil
                    }
                }
                return ready == true ? .ready : .cancelled
            }
            group.addTask("recovery.identityWait") {
                do throws(CancellationError) {
                    try await clock.sleep(for: Self.identityWait)
                    return .gaveUp
                } catch {
                    return .cancelled
                }
            }
            let first = await group.next() ?? .cancelled
            group.cancelAll()
            return first
        }
        switch outcome {
        case .ready:
            return nil
        case .gaveUp:
            Log.identity.notice("set up recovery gave up waiting for this Mac's cross-signing identity")
            return .refused(.identityStillPublishing)
        case .cancelled:
            return .timedOut
        }
    }

    /// What Create Identity finds before it makes an identity (row K11): an identity this Mac is still publishing (the
    /// silent bootstrap after sign-in, its upload not answered yet) is waited for, up to `identityWait`, since a second
    /// bootstrap started meanwhile would ask for the password to upload another identity over it, and answering would
    /// replace it. Then an identity this Mac holds and published ends the press as done, with nothing sent; one another
    /// device published ends it as that device's (`identityCreatedElsewhere`: verify this Mac instead); with none at all,
    /// nil: the press makes it. A wait that gives up changes nothing and says this Mac is still setting up its keys
    /// (`firstIdentityStillPublishing`, which says nothing of recovery).
    ///
    /// The setup it waits for may be waiting itself, out a backoff after server errors (it never gives up, and after a
    /// minute of them its next try can be two minutes off): the press, the person acting, asks it to try again at once
    /// (`AccountRuntime.retryNow`), so a server that recovered publishes the identity within seconds. If that try meets
    /// a server asking for the person's password or single sign-on, the wait ends and the press answers it through
    /// `responder`, as it answers a setup it found waiting so.
    private func identityBeforeBootstrap(responder: any UIAResponder) async -> SecurityResult? {
        let readers = readers
        let device = device
        let feed = feed
        let clock = clock
        let read: @Sendable () async -> BootstrapStanding? = {
            try? await readers.read { snapshot throws(StoreFailure) in
                BootstrapStanding(
                    readiness: try SecretStorageReadiness.of(device, in: snapshot), publishing: try IdentityOperations.identityBeingPublished(in: snapshot),
                    publisher: try IdentityOperations.operationPublishingIdentity(in: snapshot),
                    waitingForYou: try IdentityOperations.identityWaitingForAuthentication(in: snapshot).flatMap { $0.answerable ? $0.operation : nil })
            }.value
        }
        guard var standing = await read() else {
            return .failed(.internalFault)
        }
        if standing.publishing {
            Log.identity.info("create identity waits for the identity this Mac is still publishing, and asks its setup to try again now")
            if let publisher = standing.publisher {
                await owner.runtime()?.retryNow(publisher)
            }
            let outcome = await withTrackedTaskGroup(in: activity, of: IdentityWait.self) { group -> IdentityWait in
                group.addTask("identity.ownPublished") {
                    let settled = await CommitWait.until(feed: feed) { () async -> Bool? in
                        guard let now = await read() else {
                            return nil
                        }
                        return now.publishing && now.waitingForYou == nil ? nil : true
                    }
                    return settled == true ? .ready : .cancelled
                }
                group.addTask("identity.ownPublishedWait") {
                    do throws(CancellationError) {
                        try await clock.sleep(for: Self.identityWait)
                        return .gaveUp
                    } catch {
                        return .cancelled
                    }
                }
                let first = await group.next() ?? .cancelled
                group.cancelAll()
                return first
            }
            switch outcome {
            case .ready:
                guard let now = await read() else {
                    return .failed(.internalFault)
                }
                if let waiting = now.waitingForYou {
                    Log.identity.info("create identity answers the authentication the identity setup now waits for")
                    return await follow(waiting, prepared: nil, responder: responder)
                }
                standing = now
            case .gaveUp:
                Log.identity.notice("create identity gave up waiting for the identity this Mac is publishing")
                return .refused(.firstIdentityStillPublishing)
            case .cancelled:
                return .timedOut
            }
        }
        switch standing.readiness {
        case .ready:
            Log.identity.info("create identity found this Mac's identity already published; nothing was sent")
            return .completed(.done)
        case .identityNotHeld:
            return .refused(.identityCreatedElsewhere)
        case .waitingForIdentity:
            return nil
        }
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

    /// Prepares an identity operation with `prepare` and runs it (`run(_:responder:)`).
    private func identity(
        responder: any UIAResponder, _ prepare: @escaping @Sendable () throws(OperationPreparationError) -> PreparedIdentityOperation
    ) async -> SecurityResult {
        do {
            return await run(try await Self.prepared(prepare), responder: responder)
        } catch {
            return .failed(.internalFault)
        }
    }

    /// The identity operation that waits for the person's authentication (the silent setup after sign-in on a server
    /// that asks for a password or single sign-on before its first upload), when Fabric can answer what it asks for.
    private func identityWaitingForAuthentication() async -> IntentID? {
        guard let waiting = try? await readers.read({ snapshot throws(StoreFailure) in try IdentityOperations.identityWaitingForAuthentication(in: snapshot) }).value,
            waiting.answerable
        else {
            return nil
        }
        return waiting.operation
    }

    /// Starts `prepared` in the owner and follows it to its journal's end. An authentication the sheet can never finish
    /// cancels the operation and is reported as such, not as the journal's cancelled end.
    private func run(_ prepared: PreparedIdentityOperation, responder: any UIAResponder) async -> SecurityResult {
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
        return await follow(id, prepared: prepared, responder: responder)
    }

    /// Follows the identity operation `id` to its journal's end, answering its authentication through `responder`:
    /// one this gateway started (`prepared`, whose recovery key it reports), or one another part of the app started and
    /// parked waiting for the person (`prepared` nil).
    private func follow(_ id: IntentID, prepared: PreparedIdentityOperation?, responder: any UIAResponder) async -> SecurityResult {
        guard let runtime = await owner.runtime() else {
            return .failed(.storage(.ownershipLost))
        }
        let identityOperations = IdentityOperations(kinds: runtime.kinds)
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
            guard case .succeeded = end, let key = prepared?.recoveryKey else {
                return .identityOperationEnded(end)
            }
            return .completed(.recoveryKeyCreated(key))
        }
        switch followed {
        case .ended(.cancelled), .interrupted: return .cancelledByUser
        case .ended(.parked(.accountRestricted)): return .failed(.accountRestricted(await owner.currentRestriction()))
        case .ended(.succeeded), .ended(.parked): return .failed(.internalFault)
        case .ended(.failed(let reason, _)): return .failed(.connection(ConnectionNotice(reason)))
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
        case .some(.exported(let sessions, let skipped)): return .completed(.exported(sessions: sessions, skipped: skipped))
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
        return Self.result(of: await Self.outcome(of: ticket, in: runtime.keyImports))
    }

    /// What an import's outcome tells the pane; nil while it did not end. An import that stopped after merging some
    /// sessions says so with its counts (second audit F9): never "Something went wrong inside Fabric", which hid them.
    package static func result(of outcome: KeyImportOutcome?) -> SecurityResult {
        switch outcome {
        case .some(.imported(let counts)): .completed(.imported(counts))
        case .some(.failed(.file, let before)) where before == KeyImportCounts(): .failed(.file)
        case .some(.failed(.file, let before)): .failed(.importStopped(.fileUnreadable, importedBefore: before))
        case .some(.failed(let failure, _)) where failure.passphraseRejected: .refused(.keyPassphraseWrong)
        case .some(.failed(.notAnIntactExport, _)): .refused(.keyFileRejected)
        case .some(.failed(.fileChanged, let before)): .failed(.importStopped(.fileChanged, importedBefore: before))
        case .none: .timedOut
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
            Log.ui.error("a pin command could not be recorded: \(cases: error)")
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

/// The default key the user entered on the security pane, or the one the pane made, kept in memory only so the pane's
/// later backup actions can write the new backup key under it (EI 1.27, 1.28): the derived key with its key ID, never the
/// passphrase or recovery key text it came from, one value under one lock, and never written to any store or file.
nonisolated private final class EnteredRecoveryKey: Sendable {
    /// The key, once entered or made.
    private let stored = Mutex<UnlockedSecretStorageKey?>(nil)

    /// The key at hand, if any.
    var key: UnlockedSecretStorageKey? {
        stored.withLock { $0 }
    }

    /// Keeps `key` as the default key from now on, in place of the one before (nil: no key is at hand any more).
    func remember(_ key: UnlockedSecretStorageKey?) {
        stored.withLock { $0 = key }
    }
}

/// What Create Identity reads before it makes an identity.
private struct BootstrapStanding: Sendable {
    /// Whether this Mac can write with the identity's keys.
    let readiness: SecretStorageReadiness
    /// Whether an operation of this Mac is publishing an identity it has not confirmed yet.
    let publishing: Bool
    /// That operation, which a press may ask to try again at once.
    let publisher: IntentID?
    /// That operation while it waits for the person's password or single sign-on, which Fabric can answer.
    let waitingForYou: IntentID?
}

/// How the wait for this Mac's identity ended.
private enum IdentityWait: Sendable {
    /// The keys are held and published, or waiting can no longer change anything.
    case ready
    /// `SecurityGateway.identityWait` passed first.
    case gaveUp
    /// The action's task was cancelled (its deadline, a closed pane).
    case cancelled
}
