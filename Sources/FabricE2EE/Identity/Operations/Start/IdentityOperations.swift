package import FabricAPI
package import FabricCore
internal import FabricCrypto
package import FabricStore
package import FabricWork
internal import os

/// Starting, answering, cancelling and dismissing identity operations (EI 1.28, 1.34 commands `setupRecovery`,
/// `changeRecoveryKey`, `resetIdentity`, `enableBackup`, `resetBackup`, `enterRecoveryInput`,
/// `provideInteractiveAuth`), each inside the caller's fenced transaction (a command handler at import).
///
/// `start` commits the material sealed and the intent together, so the material exists before the first
/// request (Law 3). The UIA reply rewrites the parked operation's authentication in place and reopens it; a
/// cancel is accepted only while the operation is parked at the UIA prompt, before its identity upload
/// changed anything, and removes its material in the same transaction.
///
/// ```swift
/// let operations = IdentityOperations(kinds: registry)
/// let id = try operations.start(try PreparedIdentityOperation.resetIdentity(), in: &txn)
/// _ = try operations.provideAuthentication(.password(...), to: id, in: &txn)
/// ```
package struct IdentityOperations: Sendable {
    /// The registered kinds (holding `IdentityOperationsKind`).
    private let kinds: IntentKindRegistry

    /// Operations over the runtime's kinds.
    package init(kinds: IntentKindRegistry) {
        self.kinds = kinds
    }

    /// Starts `prepared` as a new intent with its journal row; material of operations cancelled earlier is
    /// swept first. Returns the operation's ID.
    @discardableResult
    package func start(_ prepared: PreparedIdentityOperation, id: IntentID = IntentID.random(), in txn: inout WriteTransaction)
        throws(StoreFailure) -> IntentID
    {
        try IdentityJournal.sweepOrphans(in: &txn)
        var payload = IdentityOperationPayload(operation: id, kind: prepared.kind)
        payload.facts.target = prepared.target
        let intent = NewIntent<IdentityOperationsKind>(
            id: id, payload: payload, key: IdempotencyKey(kind: IdentityOperationsKind.id, natural: id.bytes), source: .internalWork,
            dependencies: [], trace: TraceID.random())
        switch try IntentCreator(kinds: kinds).insert(intent, in: &txn) {
        case .inserted:
            try IdentityJournal.insert(id, kind: prepared.kind, material: prepared.material, in: &txn)
            Log.identity.info("identity operation \(prepared.kind.code.rawValue, privacy: .public) started")
        case .alreadyPresent, .alreadyLive:
            break
        }
        return id
    }

    /// The user's answer to the UIA prompt of a parked operation: the stage answer goes into its payload and the
    /// operation runs again; a wrong answer is answered by the server with a new challenge, which parks it again.
    package func provideAuthentication(_ auth: UIAAuthData, to operation: IntentID, in txn: inout WriteTransaction) throws(StoreFailure)
        -> AuthenticationReply
    {
        let control = IntentControl(kinds: kinds)
        let amended = try control.amend(operation, as: IdentityOperationsKind.self, in: &txn) { payload in
            var answered = payload
            answered.authentication = .submitting(auth)
            return answered
        }
        guard case .applied = amended else {
            return .notWaiting
        }
        _ = try control.reopen(operation, in: &txn)
        return .resumed
    }

    /// Cancels an operation parked at its UIA prompt (nothing published yet) and removes its material.
    package func cancel(_ operation: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> CancelOutcome {
        let outcome = try IntentControl(kinds: kinds).cancel(operation, in: &txn)
        if case .cancelled = outcome {
            try IdentityJournal.delete(operation, in: &txn)
        }
        return outcome
    }

    /// Runs a parked or failed operation again (the user's "retry", or the verdict's `resumeOperation`).
    package func resume(_ operation: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) -> ReopenOutcome {
        try IntentControl(kinds: kinds).reopen(operation, in: &txn)
    }

    /// The verdict's `privateKeysMismatchPublished` repair (EI 1.26): forgets the held private keys of
    /// `usages` that no longer derive the published keys (they are useless after a reset elsewhere); a key that
    /// matches again by now is kept. Returns the usages dropped.
    @discardableResult
    package func dropStalePrivateKeys(_ usages: [PrivateKeyUsage], of own: OwnDevice, in txn: inout WriteTransaction) throws(StoreFailure)
        -> [PrivateKeyUsage]
    {
        let nid: UserNid? =
            switch try txn.lookup(own.user) {
            case .interned(let nid): nid
            case .notInterned: nil
            }
        var dropped: [PrivateKeyUsage] = []
        for usage in usages {
            guard case .found(let held) = try PrivateKeyStore.key(usage, in: txn), let role = usage.crossSigningRole else {
                continue
            }
            if let nid, case .found(let published) = try CrossSigningKeys.key(role, of: nid, in: txn), published.validity == .valid,
                published.publicKey == held.publicKey
            {
                continue
            }
            try PrivateKeyStore.remove(usage, in: &txn)
            dropped.append(usage)
        }
        Log.identity.notice("dropped \(dropped.count, privacy: .public) stale private keys")
        return dropped
    }

    /// Forgets an ended operation once the user saw how it ended.
    package func dismiss(_ operation: IntentID, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .row(_, .ended) = try IdentityJournal.status(of: operation, in: txn) else {
            return
        }
        try IdentityJournal.delete(operation, in: &txn)
    }

    /// The recovery key an operation of this Mac made and showed once, kept sealed since it succeeded because the person
    /// has not confirmed they saved it (`IdentityJournal.end`). Only a key that opens the account's current default key
    /// is offered: one replaced since, here or on another device, opens nothing and is never shown again; a key whose
    /// default has not come back with a sync batch yet waits.
    package static func keptRecoveryKey<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> KeptRecoveryKey
    {
        guard let kept = try IdentityJournal.keptKeys(in: source).last else {
            return .none
        }
        let contents = try SecretStorageReading.contents(in: source)
        let text = kept.key.recoveryKey
        guard case .success(let unlocked) = RecoveryValidator.unlock(.recoveryKey(text), against: contents), contents.defaultKey == .key(unlocked.keyId)
        else {
            return .none
        }
        return .awaitingConfirmation(text)
    }

    /// The person confirmed they saved `key`: the operation that kept it forgets it, as every key of an ended operation
    /// is forgotten. False when no kept key is `key` (a newer key replaced it, or it was confirmed already); nothing
    /// else changes.
    package func confirmKeptRecoveryKey(_ key: RecoveryKeyText, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard let kept = try IdentityJournal.keptKeys(in: txn).first(where: { $0.key.isEncoded(by: key) }) else {
            return false
        }
        try IdentityJournal.confirmKeptKey(kept.operation, in: &txn)
        return true
    }

    /// How long this Mac waits for an identity it is publishing (`identityBeingPublished`) before it acts as if nothing
    /// were under way: Create Identity and Set Up Recovery wait this long before they give up, and Settings' This Mac row
    /// says the identity is being set up no longer than this. Right after a new account's sign-in the silent bootstrap
    /// publishes it within seconds once this device's keys are uploaded and the account's own keys read.
    package static let publishingWait = Duration.seconds(60)

    /// Whether an operation of this store has uploaded, or is about to upload, a new cross-signing identity it has not
    /// confirmed yet (the silent bootstrap, a reset): until it confirms, the identity on the server may be this Mac's own
    /// in a moment, and starting another identity operation would upload a second one over it.
    package static func identityBeingPublished<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure) -> Bool {
        if case .pending = try IdentityJournal.unpublishedIdentity(in: source) {
            return true
        }
        return false
    }

    /// The identity operation publishing this Mac's identity (the silent setup after sign-in, or a reset) that waits for
    /// the person: parked at its authentication because the server asked for a password or a single sign-on before its
    /// first upload, and nobody may be following it to answer. Nil while none waits so. Its `answerable` says whether
    /// Fabric can answer the server's challenge at all (`UIAPlanner.chosenFlow` over the stages a parked operation
    /// takes), so a window offers its button only then.
    package static func identityWaitingForAuthentication(in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> IdentityAwaitingAuthentication? {
        guard case .pending(let id) = try IdentityJournal.unpublishedIdentity(in: snapshot),
            case .found(let header) = try IntentRecords.header(of: id, in: snapshot), case .parked = header.state,
            case .known(.interactiveAuthRequired) = header.parkReason,
            case .found(let payload) = try IntentRecords.payload(of: id, as: IdentityOperationsKind.self, in: snapshot),
            let challenge = payload.pendingChallenge
        else {
            return nil
        }
        return IdentityAwaitingAuthentication(
            operation: id, answerable: UIAPlanner.chosenFlow(of: challenge, supported: .parkedOperation) != nil)
    }

    /// The operation publishing a new identity this store has not confirmed yet (`identityBeingPublished`), which a
    /// press that waits for it may ask to try again at once; nil while none does.
    package static func operationPublishingIdentity<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> IntentID?
    {
        if case .pending(let id) = try IdentityJournal.unpublishedIdentity(in: source) {
            return id
        }
        return nil
    }

    /// Where `operation` stands, as its journal row says.
    package static func status<Source: CryptoStateSource & ~Copyable>(of operation: IntentID, in source: borrowing Source)
        throws(StoreFailure) -> IdentityOperationStatus
    {
        switch try IdentityJournal.status(of: operation, in: source) {
        case .noRow: .unknown
        case .row(_, .running(let step)): .running(step)
        case .row(_, .compensating(let step)): .compensating(step)
        case .row(_, .ended(let end)): .ended(end)
        }
    }

    /// The silent bootstrap that already published this store's identity, if one did (EI 1.12, 1.28).
    package static func succeededBootstrap<Source: CryptoStateSource & ~Copyable>(in source: borrowing Source) throws(StoreFailure)
        -> BootstrapHistory
    {
        try IdentityJournal.succeededBootstrap(in: source)
    }

    /// The consent `operation` asks for once it ended `consentRequired`: the server's key count the user must accept
    /// to lose before `resetBackup(.acceptedLoss(keysAtRisk:))` replaces the backup (EI 1.27, C73).
    package static func consentRequest<Source: CryptoStateSource & ~Copyable>(of operation: IntentID, in source: borrowing Source)
        throws(StoreFailure) -> BackupConsentRequest
    {
        try IdentityJournal.consentRequest(of: operation, in: source)
    }
}

/// The recovery key this Mac made and keeps until the person confirms they saved it.
package enum KeptRecoveryKey: Sendable, Equatable {
    /// None: every key made here was confirmed, or none opens the current default key.
    case none
    /// The key, which opens the current default key.
    case awaitingConfirmation(RecoveryKeyText)
}

/// The consent an ended identity operation asks for (EI 1.27, C73).
package enum BackupConsentRequest: Sendable, Equatable {
    /// None: the operation did not end `consentRequired`, or its row is gone.
    case none
    /// Replacing the backup loses keys: the server's key count of the version to replace, which the consent names.
    case keysAtRisk(Int64)
}

/// What a UIA reply did.
package enum AuthenticationReply: Sendable, Equatable {
    /// The operation runs again with the answer.
    case resumed
    /// The operation is not parked at its UIA prompt.
    case notWaiting
}

/// Where an identity operation stands.
package enum IdentityOperationStatus: Sendable, Equatable {
    /// No journal row: never started, cancelled, or dismissed.
    case unknown
    /// Running at this journal step.
    case running(JournalStepNumber)
    /// Undoing its secret-storage entries (compensation step k).
    case compensating(Int64)
    /// Ended this way.
    case ended(IdentityOperationEnd)
}

/// An identity operation parked until the person authenticates (`IdentityOperations.identityWaitingForAuthentication`).
package struct IdentityAwaitingAuthentication: Sendable, Hashable {
    /// The parked operation, which a responder answers by following it.
    package let operation: IntentID
    /// Whether Fabric can answer what the server asks for (a password, or a page in the browser for a single sign-on).
    package let answerable: Bool

    /// An operation waiting so.
    package init(operation: IntentID, answerable: Bool) {
        self.operation = operation
        self.answerable = answerable
    }
}
