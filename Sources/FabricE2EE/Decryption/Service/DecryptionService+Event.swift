internal import FabricCore
internal import FabricCrypto
internal import FabricProtocol
internal import FabricStore
internal import os

/// Decryption of one event inside the writer's transaction (EI 1.20), shared by every path: the batch's step 5,
/// late keys and the re-decryption job.
extension DecryptionService {
    /// Decrypts `event` of `room` and records the outcome: a decrypted row, or an undecryptable row with its
    /// reason (and a key request where one helps). An event already decrypted is left as it is: a re-delivered
    /// or re-paginated event is never decrypted twice (C74). `source` says where the event's session comes from:
    /// looked up here unless the caller already read it in this transaction.
    func decrypt(
        _ event: EncryptedEventRef, in room: RoomId, prepared: PreDecryption?, source: SessionSource = .lookUp,
        txn: inout WriteTransaction
    ) throws(StoreFailure) -> EventDecryptionOutcome {
        guard case .absent = try DecryptedEventStore.presence(of: event.nid, in: txn) else {
            return .alreadyDecrypted
        }
        let target = DecryptionTarget(
            event: event, room: room, roomNid: try txn.intern(room), sender: try txn.intern(event.sender))
        switch event.session {
        case .unsupported(let algorithm):
            return try record(.unsupportedAlgorithm(algorithm), session: nil, for: target, in: &txn)
        case .missing:
            return try record(.invalid(.missingSessionId), session: nil, for: target, in: &txn)
        case .named(let session, let ciphertext):
            guard let message = try? MegolmMessage(base64: ciphertext.ciphertext) else {
                return try record(.invalid(.malformedCiphertext), session: session, for: target, in: &txn)
            }
            guard let stored = try source.session(named: session, in: txn) else {
                if try bindHeldBackupCopy(of: session, for: target, in: &txn) {
                    return try decrypt(event, in: room, prepared: nil, source: .lookUp, txn: &txn)
                }
                if try bindHeldImportCopy(of: session, for: target, in: &txn) {
                    return try decrypt(event, in: room, prepared: nil, source: .lookUp, txn: &txn)
                }
                return try undecryptable(session: session, ciphertext: ciphertext, held: .absent, for: target, in: &txn)
            }
            if let key = ciphertext.senderKey, let claimed = try? Curve25519PublicKey(base64: key), claimed != stored.sender.curve {
                return try record(.invalid(.senderMismatch), session: session, for: target, in: &txn)
            }
            if let device = ciphertext.deviceId,
                case .device(let actual, _, _) = try SenderVerdict.evidence(of: stored.sender, in: txn), device != actual
            {
                return try record(.invalid(.senderMismatch), session: session, for: target, in: &txn)
            }
            let outcome: PreDecryptedOutcome =
                switch (prepared?.observation, prepared?.outcome) {
                case (.found(let version), .some(.decrypted(let result))) where version == stored.rowVersion: .decrypted(result)
                case (.found(let version), .some(.failed(let failure))) where version == stored.rowVersion: .failed(failure)
                default: attempt(message, with: stored.state)
                }
            switch outcome {
            case .decrypted(let decryption):
                return try accept(decryption, session: session, stored: stored, for: target, in: &txn)
            case .failed(.unknownMessageIndex(let first)):
                return try undecryptable(session: session, ciphertext: ciphertext, held: .ratchetedPast(first), for: target, in: &txn)
            case .failed(.badSignature):
                return try record(.invalid(.badSignature), session: session, for: target, in: &txn)
            case .failed(.badMac):
                return try record(.invalid(.badMac), session: session, for: target, in: &txn)
            case .failed(.badCiphertext), .failed(.cipher):
                return try record(.invalid(.badCiphertext), session: session, for: target, in: &txn)
            case .failed(.malformedMessage), .failed(.malformedSessionKey), .failed(.keyGeneration), .failed(.signingFailed),
                .notAttempted:
                return try record(.invalid(.malformedCiphertext), session: session, for: target, in: &txn)
            }
        }
    }

    /// Validates a decrypted payload, checks the sender and the replay guard, and stores it.
    private func accept(
        _ decryption: MegolmDecryption, session: FabricCore.MegolmSessionId, stored: StoredInboundSession, for target: DecryptionTarget,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> EventDecryptionOutcome {
        let payload: DecryptedPayload
        switch MegolmPlaintextReader.payload(of: decryption.plaintext, container: target.room) {
        case .success(let valid): payload = valid
        case .failure(let invalidity): return try record(.invalid(invalidity), session: session, for: target, in: &txn)
        }
        let binding: SenderBinding
        switch SenderVerdict.binding(of: stored.sender, eventSender: target.sender) {
        case .success(let bound): binding = bound
        case .failure(let invalidity): return try record(.invalid(invalidity), session: session, for: target, in: &txn)
        }
        guard case .claimed = try ReplayGuard.claim(session: stored.nid, index: decryption.index, by: target.event.id, in: &txn)
        else {
            Log.crypto.error(
                "megolm index \(decryption.index.value, privacy: .public) reused by another event of session \(session.rawValue, privacy: .private(mask: .hash))"
            )
            return try record(.duplicateIndex, session: session, for: target, in: &txn)
        }
        let sender = RecordedSender(evidence: try SenderVerdict.evidence(of: stored.sender, in: txn), binding: binding)
        try DecryptedEventStore.record(
            NewDecryptedEvent(
                event: target.event.nid, room: target.roomNid, session: session, index: decryption.index, payload: payload,
                sender: sender),
            scope: target.scope, in: &txn)
        try UndecryptableStore.delete(target.event.nid, effect: .changes([.decryption: [target.scope]]), in: &txn)
        if case .pendingDevice = sender.evidence {
            try PendingEvidence.note(session, owner: stored.sender.user, in: &txn)
        }
        Log.crypto.debug("event decrypted with session \(session.rawValue, privacy: .private(mask: .hash))")
        return .decrypted
    }

    /// Binds the backup's held copy of `session` (`HeldBackupCopies`), whose owner the restore could not name, to this
    /// message's sender and stores it: the first message that asks for the session names its owner, as a message
    /// already waiting at restore time does (`SessionAttribution`). The copy is stored with provenance `backup`, so the
    /// message shows the backup's shield; later messages of the session from anyone else are refused as for any
    /// session (`SenderVerdict`). A copy filed under another room, of a version this Mac holds no key for, or that no
    /// longer decrypts is not bound. Returns whether the session is now stored.
    private func bindHeldBackupCopy(of session: FabricCore.MegolmSessionId, for target: DecryptionTarget, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard let held = try HeldBackupCopies.copy(of: session, in: txn), held.room == target.roomNid else {
            return false
        }
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known, version.version == held.version, let key = try BackupKeys.openingKey(for: version, in: txn) else {
            return false
        }
        guard case .copy(let decoded) = BackupSessionDecryption.decrypt(held.data, filedAs: session, with: key), let claimed = decoded.claimedEd25519
        else {
            try HeldBackupCopies.drop(session, in: &txn)
            return false
        }
        let copy = InboundCopy(
            state: decoded.state, room: target.roomNid, sender: InboundSender(curve: decoded.senderKey, user: target.sender, claimedEd25519: claimed),
            provenance: .backup(held.version), sharedHistory: decoded.sharedHistory)
        var waiting = WaitingSessions()
        let merged = try merge(copy, waiting: &waiting, in: &txn)
        try HeldBackupCopies.drop(session, in: &txn)
        switch merged {
        case .stored, .improved:
            try BackupEligibility.markRestored(session, generation: state.generation, in: &txn)
            Log.backup.info("a held backup copy was bound to the first message of its session")
            return true
        case .authenticated, .unchanged:
            return true
        case .rejected:
            return false
        }
    }

    /// Binds the held copy of `session` from an imported key file (`HeldImportCopies`), whose owner the import could not
    /// name, to this message's sender and stores it with provenance `imported(keyExport)`, as `bindHeldBackupCopy` does
    /// for the backup's: the message shows the import's shield, and later messages of the session from anyone else are
    /// refused (`SenderVerdict`). A copy filed under another room is not bound. Returns whether the session is now stored.
    private func bindHeldImportCopy(of session: FabricCore.MegolmSessionId, for target: DecryptionTarget, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Bool
    {
        guard let held = try HeldImportCopies.copy(of: session, in: txn), held.room == target.roomNid else {
            return false
        }
        let copy = InboundCopy(
            state: held.state, room: target.roomNid,
            sender: InboundSender(curve: held.senderKey, user: target.sender, claimedEd25519: held.claimed),
            provenance: .imported(.keyExport), sharedHistory: held.sharedHistory)
        var waiting = WaitingSessions()
        let merged = try merge(copy, waiting: &waiting, in: &txn)
        try HeldImportCopies.drop(session, in: &txn)
        switch merged {
        case .stored, .improved, .authenticated, .unchanged:
            Log.backup.info("a held imported key was bound to the first message of its session")
            return true
        case .rejected:
            return false
        }
    }

    /// Classifies an event whose session copy is absent or starts too late, records the reason, and requests the
    /// key where a request can help (EI 1.22).
    private func undecryptable(
        session: FabricCore.MegolmSessionId, ciphertext: MegolmCiphertext, held: HeldSession, for target: DecryptionTarget,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> EventDecryptionOutcome {
        var facts = try UTDFactsReader.facts(
            for: target.event, room: target.room, session: session, ciphertext: ciphertext, held: held, sources: sources,
            in: txn)
        var reason = UTDClassifier.classify(facts)
        // A message of history fetched for search waits its turn in the bounded queue instead of asking now, unless its
        // conversation is on screen; it reads as asked for meanwhile, and the queue's job asks through this same path
        // later (`HistoryKeyRequests`).
        if HistoryKeyRequests.isHistoryPage(txn.origin), case .noUsableBackup = facts.backup, Self.backupCanHelp(reason),
            try priority(of: target, in: txn) != .focused
        {
            let wouldRequest = if try BackupFetches(creator: requests.creator).wouldStart(session, in: txn) {
                true
            } else {
                try requests.wouldAsk(session, in: txn)
            }
            if wouldRequest {
                try HistoryKeyRequests.queue(session, sentAt: target.event.originServerTimestamp, in: &txn)
                return try record(reason, session: session, for: target, in: &txn)
            }
        }
        // The backup may hold the key the restore did not bring (its room was restored before, or another device added
        // the key since): one on-demand fetch per session and backup version asks, and the message waits for it.
        if case .noUsableBackup = facts.backup, Self.backupCanHelp(reason),
            try BackupFetches(creator: requests.creator).ensureOnce(session, room: target.room, in: &txn)
        {
            facts = try UTDFactsReader.facts(
                for: target.event, room: target.room, session: session, ciphertext: ciphertext, held: held, sources: sources,
                in: txn)
            reason = UTDClassifier.classify(facts)
        }
        // A message of a conversation on screen does not wait for the full restore to reach its room: its session is
        // fetched from the backup now, once per session and version (the owner's report of 2026-11-17). The restore
        // takes the session's copy later as it would.
        if case .fetchPending = facts.backup, try priority(of: target, in: txn) == .focused {
            _ = try BackupFetches(creator: requests.creator).ensureOnce(session, room: target.room, in: &txn)
        }
        switch (reason, facts.backup) {
        case (.keyNotYetReceived, .noUsableBackup), (.sentBeforeThisDevice, .noUsableBackup),
            (.ratchetedPastIndex, .noUsableBackup):
            try requests.ensure(session, room: target.room, roomNid: target.roomNid, in: &txn)
        case (_, .noUsableBackup), (_, .fetchPending), (_, .copyUnusable):
            break
        }
        return try record(reason, session: session, for: target, in: &txn)
    }

    /// Whether the backup can hold the key of a message undecryptable for `reason`: its key never arrived, it predates
    /// this device, or the held copy starts too late.
    private static func backupCanHelp(_ reason: UndecryptableReason) -> Bool {
        switch reason {
        case .keyNotYetReceived, .sentBeforeThisDevice, .ratchetedPastIndex: true
        case .sentBeforeJoin, .withheld, .awaitingBackup, .backupCopyUnusable, .olmChannelBroken, .duplicateIndex, .invalid, .unsupportedAlgorithm,
            .askingOtherDevices, .unknown:
            false
        }
    }

    /// Records `reason` for the target.
    private func record(
        _ reason: UndecryptableReason, session: FabricCore.MegolmSessionId?, for target: DecryptionTarget, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> EventDecryptionOutcome {
        try UndecryptableStore.record(
            NewUndecryptable(
                event: target.event.nid, room: target.roomNid, session: session, sender: target.sender, reason: reason,
                priority: try priority(of: target, in: txn)),
            scope: target.scope, in: &txn)
        Log.crypto.debug("event undecryptable: \(cases: reason)")
        return .undecryptable(reason)
    }

    /// The re-decryption priority of the target: its room is shown, it would notify, or neither.
    private func priority(of target: DecryptionTarget, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> RedecryptPriority
    {
        if case .app(let app) = txn.context.attention, app.shownTimelines.contains(where: { $0.room == target.room }) {
            return .focused
        }
        guard case .known(.candidate) = try sources.relevance.relevance(of: target.event, in: target.room, txn: txn) else {
            return .background
        }
        return .notifyCandidate
    }
}

/// What decrypting one event did.
enum EventDecryptionOutcome: Sendable, Equatable {
    /// Decrypted and stored.
    case decrypted
    /// A decryption row already existed.
    case alreadyDecrypted
    /// Recorded as undecryptable for this reason.
    case undecryptable(UndecryptableReason)
}

/// Where `decrypt` finds the session an event names.
///
/// The late-key paths decrypt many waiting events of the sessions they have just read in the same transaction;
/// looking each session up again per event decodes its row and validates its keys every time, which was a
/// quarter of the inline budget's time (FabricBench `e2ee.redecrypt200OnLateKey`). Inbound session rows change
/// only through merges, and none runs while waiting events are decrypted, so the copy read before stays current.
enum SessionSource {
    /// Look the session up in the transaction.
    case lookUp
    /// The caller read this copy of the session `named` in this transaction, with no merge since.
    case held(StoredInboundSession, named: FabricCore.MegolmSessionId)

    /// The held copy of `session`, from the caller when it holds that session, otherwise from the store.
    func session(named session: FabricCore.MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure)
        -> StoredInboundSession?
    {
        switch self {
        case .held(let stored, let name) where name == session:
            return stored
        case .held, .lookUp:
            guard let id = CryptoSessionID(session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: txn) else {
                return nil
            }
            return stored
        }
    }
}

/// One event being decrypted, with its interned room and sender.
private struct DecryptionTarget {
    /// The event.
    let event: EncryptedEventRef
    /// Its container room.
    let room: RoomId
    /// The room's integer.
    let roomNid: RoomNid
    /// The sender's integer.
    let sender: UserNid

    /// The change scope of the event's rows.
    var scope: DirtyScope { .event(room, event.id) }
}
