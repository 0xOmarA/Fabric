package import FabricCore
package import FabricCrypto
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// Decryption of room events (EI 1.20): pre-decryption against a reader snapshot, decryption inside the batch
/// transaction, the replay guard, the undecryptable index, late keys and the removal of plaintext with redacted
/// and evicted events.
///
/// Megolm inbound state is immutable between merges, so pre-decryption needs no writer: DC's prepare stage runs
/// `preDecrypt` per room concurrently, and `CryptoIngest.decryptRoomEvents` reuses each result whose session row
/// version is unchanged, decrypting again otherwise and always looking up again a session the snapshot did not
/// hold (attack R1-B15). Every outcome is recorded under the single writer, so a key can never slip between
/// "failed" and "recorded" (element-web#5001). No consumer decrypts by itself: results are primary data marked
/// `decryption` (backbone 2.3).
///
/// ```swift
/// let decryption = DecryptionService(device: own, creator: creator, sources: sources)
/// let prepared = try await decryption.preDecrypt(refs, room: room, readers: readers)   // prepare stage
/// try decryption.eventRedacted(nid, room: room, event: eventId, in: &txn)                 // DC's redaction step
/// ```
package struct DecryptionService: Sendable {
    /// This device.
    let device: OwnDevice
    /// What other subsystems answer.
    let sources: DecryptionSources
    /// Outgoing key requests.
    let requests: KeyRequests
    /// Advanced ratchets, an optimisation only.
    let cache: MegolmRatchetCache
    /// Counts Megolm decryptions.
    package let meter: DecryptionMeter

    /// Waiting events one transaction decrypts inline, across every key it imports (backbone 2.3, EI 1.20).
    package let inlineBudget: DecryptionBudget

    /// A service for `device`, creating key requests through `creator` (whose registry holds `RequestKeyKind`)
    /// and reading other subsystems through `sources`.
    package init(
        device: OwnDevice, creator: IntentCreator, sources: DecryptionSources, cache: MegolmRatchetCache = MegolmRatchetCache(),
        meter: DecryptionMeter = DecryptionMeter(), inlineBudget: DecryptionBudget = .standard
    ) {
        self.init(
            device: device, creator: creator, sources: sources, requests: .ownDevices, cache: cache, meter: meter, inlineBudget: inlineBudget)
    }

    /// A service for `device` that asks for keys as `requests` says (a guest asks nobody, EI 1.22, 1.36).
    package init(
        device: OwnDevice, creator: IntentCreator, sources: DecryptionSources, requests policy: KeyRequestPolicy,
        cache: MegolmRatchetCache = MegolmRatchetCache(), meter: DecryptionMeter = DecryptionMeter(),
        inlineBudget: DecryptionBudget = .standard
    ) {
        self.device = device
        self.sources = sources
        requests = KeyRequests(device: device, creator: creator, policy: policy)
        self.cache = cache
        self.meter = meter
        self.inlineBudget = inlineBudget
    }

    /// Pre-decrypts `events` of `room` against `snapshot` (DC's prepare stage): events already decrypted are
    /// skipped, every other Megolm event records its session observation and, when the session is held, the
    /// outcome of decrypting with it.
    package func preDecrypt(_ events: [EncryptedEventRef], room: RoomId, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> PreparedDecryptions
    {
        var results: [EventNid: PreDecryption] = [:]
        let interval = Signposts.begin(.cryptoMegolmBatch)
        defer { interval.end() }
        for event in events {
            guard case .absent = try DecryptedEventStore.presence(of: event.nid, in: snapshot),
                case .named(let session, let ciphertext) = event.session
            else {
                continue
            }
            results[event.nid] = try preDecrypt(session: session, ciphertext: ciphertext, in: snapshot)
        }
        return PreparedDecryptions(results: results, preparedAt: .known(snapshot.version))
    }

    /// Pre-decrypts `events` of `room` on a snapshot of `readers`, off the caller's executor.
    @concurrent package func preDecrypt(_ events: [EncryptedEventRef], room: RoomId, readers: ReaderPool) async
        throws(StoreFailure) -> PreparedDecryptions
    {
        try await readers.read { snapshot throws(StoreFailure) in try preDecrypt(events, room: room, in: snapshot) }.value
    }

    /// DC's redaction step (DC 8.7, C90): deletes the event's decryption and undecryptable rows in the redacting
    /// transaction, so no plaintext of a redacted event survives. The replay guard keeps its index use, so a
    /// replay of the redacted event's index is still flagged.
    package func eventRedacted(_ event: EventNid, room: RoomId, event id: EventId, in txn: inout WriteTransaction)
        throws(StoreFailure)
    {
        let effect = StatementEffect.changes([.decryption: [.event(room, id)]])
        try DecryptedEventStore.delete(event, effect: effect, in: &txn)
        try UndecryptableStore.delete(event, effect: effect, in: &txn)
    }

    /// DC's eviction chunk (DC 16, EI 1.20): deletes the evicted events' decryption rows and their index uses,
    /// never their undecryptable rows (undecryptable events are never evicted). The timeline marks of the
    /// eviction are DC's; these deletions are bookkeeping.
    package func eventsEvicted(_ events: [EventNid], in txn: inout WriteTransaction) throws(StoreFailure) {
        for event in events {
            for use in try DecryptedEventStore.indexUse(of: event, in: txn) {
                guard let session = try? FabricCore.MegolmSessionId(use.session) else {
                    continue
                }
                try ReplayGuard.release(session: session, index: use.index, in: &txn)
            }
            try DecryptedEventStore.delete(event, effect: .bookkeeping, in: &txn)
        }
    }

    /// Decrypts events a fetch placed or stored (a `/messages` page, a `/context` island, a fetch by ID) inside the
    /// fetch's transaction, as step 5 decrypts a sync batch's (DC 7.4, 8.8; DC 16 "a re-paginated page re-decrypts
    /// locally"): the room's stored inbound sessions decrypt them without any request, an event already decrypted is
    /// left alone, and one whose session is not held is recorded undecryptable like a synced one. `room` is the
    /// container room, the only room a payload may name.
    package func decryptFetched(_ events: [EncryptedEventRef], room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard !events.isEmpty else {
            return
        }
        let interval = Signposts.begin(.cryptoMegolmBatch)
        defer { interval.end() }
        for event in events {
            _ = try decrypt(event, in: room, prepared: nil, txn: &txn)
        }
    }

    /// DC's forgotten-room chunk (DC 16 "Forgotten rooms"): deletes the events' decryption rows and index uses, as
    /// eviction does, and their undecryptable rows too, because a forgotten room's history goes whole and no later page
    /// brings it back. The room's sessions stay (EI never deletes inbound sessions).
    package func eventsForgotten(_ events: [EventNid], in txn: inout WriteTransaction) throws(StoreFailure) {
        try eventsEvicted(events, in: &txn)
        for event in events {
            try UndecryptableStore.delete(event, effect: .bookkeeping, in: &txn)
        }
    }

    /// Delivers session copies from one source (backup fetch and restore, import, history bundles, own outbound
    /// sessions, retired-store salvage) in their own transaction: each is merged (EI 1.21), and the waiting
    /// events of every delivered session decrypt within this transaction's 200-event budget, the rest marked for
    /// the re-decryption job (EI 1.20).
    package func deliver(_ copies: [InboundCopy], in txn: inout WriteTransaction) throws(StoreFailure) -> DeliverySummary {
        var waiting = WaitingSessions()
        var summary = DeliverySummary()
        for copy in copies {
            let outcome = try merge(copy, waiting: &waiting, in: &txn)
            summary.count(outcome)
        }
        summary.lateKeys = try decryptWaiting(waiting, in: &txn)
        return summary
    }

    /// Pre-decrypts one Megolm event against the snapshot.
    private func preDecrypt(
        session: FabricCore.MegolmSessionId, ciphertext: MegolmCiphertext, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> PreDecryption {
        guard let id = CryptoSessionID(session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: snapshot)
        else {
            return PreDecryption(observation: .absent, outcome: .notAttempted)
        }
        guard let message = try? MegolmMessage(base64: ciphertext.ciphertext) else {
            return PreDecryption(observation: .found(stored.rowVersion), outcome: .notAttempted)
        }
        return PreDecryption(observation: .found(stored.rowVersion), outcome: attempt(message, with: stored.state))
    }

    /// Decrypts `message` with `state`, counting the decryption.
    func attempt(_ message: MegolmMessage, with state: MegolmInboundState) -> PreDecryptedOutcome {
        meter.record()
        do {
            return .decrypted(try Megolm.decryptNow(state, message, cache: cache))
        } catch {
            return .failed(error)
        }
    }
}

/// What delivering session copies did.
package struct DeliverySummary: Sendable, Equatable {
    /// New sessions stored.
    package var stored = 0
    /// Held sessions that now start earlier.
    package var improved = 0
    /// Held sessions whose provenance became authenticated.
    package var authenticated = 0
    /// Copies that changed nothing.
    package var unchanged = 0
    /// Copies refused (another room, sender or signing key, or a ratchet that does not connect).
    package var rejected = 0
    /// The waiting events decrypted or deferred.
    package var lateKeys = LateKeySummary()

    /// An empty summary.
    package init() {}

    /// Counts one merge outcome.
    mutating func count(_ outcome: MergeOutcome) {
        switch outcome {
        case .stored: stored += 1
        case .improved: improved += 1
        case .authenticated: authenticated += 1
        case .unchanged: unchanged += 1
        case .rejected: rejected += 1
        }
    }
}

/// A session ID in both forms: the event's text and FabricCrypto's key-derived ID the session store reads by.
struct CryptoSessionID {
    /// The text form.
    let text: FabricCore.MegolmSessionId
    /// The crypto form.
    let crypto: FabricCrypto.MegolmSessionId

    /// The crypto ID of `text`; a text that is not an Ed25519 key names no session Fabric can hold.
    init?(_ text: FabricCore.MegolmSessionId) {
        guard let key = try? Ed25519PublicKey(base64: text.rawValue) else {
            return nil
        }
        self.text = text
        crypto = FabricCrypto.MegolmSessionId(signingKey: key)
    }
}

/// How many waiting events one transaction decrypts inline when it imports keys (backbone 2.3, EI 1.20): the rest are
/// marked for `e2ee.redecrypt`, so a key that unlocks thousands of events never holds the writer for long.
package struct DecryptionBudget: Sendable, Equatable {
    /// Waiting events decrypted inline per transaction.
    package let inlineEvents: Int

    /// Production: 200 events per transaction.
    package static let standard = DecryptionBudget(inlineEvents: 200)

    /// A budget of `inlineEvents`, raised to one when below, so a transaction that imports a key decrypts at least one
    /// of its events.
    package init(inlineEvents: Int) {
        self.inlineEvents = max(inlineEvents, 1)
    }
}
