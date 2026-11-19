package import FabricAPI
package import FabricCore
package import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.backupUpload` (EI 1.27, 1.34; C72): uploads the sessions the current backup version does not hold.
///
/// Event-triggered, never by a timer: the runtime wakes its drain when sessions are stored and when the backup
/// state changes, and the drain runs chunks until nothing is eligible. A chunk reads up to 100 eligible
/// sessions from a reader snapshot, encrypts their `session_data` off the writer and puts them with one
/// `PUT /room_keys/keys?version=v` (`is_verified` true only for direct copies from devices of verified users),
/// then one short transaction marks the sessions whose row did not change since the read with the generation
/// they were uploaded under. A version or generation that moved meanwhile discards the chunk. Either owner
/// drains it (`anyOwner`), so sessions the agent received reach the backup (backup report mode 7).
///
/// Uploads go only to a version whose trust allows them (`BackupTrustEvaluation`), and only while the user has
/// not disabled backup. A stored trust that the inputs no longer support is rewritten by a chunk of its own
/// first. That decision is `BackupUploadStanding`, which the identity operations' wait on the drain reads too.
/// `M_WRONG_ROOM_KEYS_VERSION` (another version is current) and `M_NOT_FOUND` (the version was deleted, as another
/// client's reset or Turn Off Key Storage does) record that the version must be read again (stored trust
/// `notApplicable`, which pauses uploads) and request the read; Fabric never creates a version in response (C73). A
/// `M_NOT_FOUND` retried as a failure would never succeed, and nothing else would ask for the read, so the store would
/// keep the deleted version as current until the next relaunch. Logs carry counts only.
///
/// ```swift
/// try jobs.register(BackupUploadJob(device: own, sender: coordinator, creator: creator))
/// ```
package struct BackupUploadJob: DeferredJob {
    /// `e2ee.backupUpload`.
    package static let name = JobName("e2ee.backupUpload")
    /// The app or the agent.
    package static let drainPolicy = DrainPolicy.anyOwner
    /// Level 4: background maintenance that yields to sync and sends (backbone 6.6).
    package static let priority = JobPriority.normal
    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// Creates the version read after a wrong-version answer.
    private let reads: BackupVersionReads
    /// How many sessions one chunk uploads.
    package let limits: BackupUploadLimits
    /// Encrypts one session's copy for the version's key.
    private let cipher: SessionBackupCipher

    /// A job uploading for `device` through `sender`, `limits.sessionsPerChunk` sessions per chunk; `creator`'s registry
    /// holds `ReadBackupVersionKind`.
    package init(device: OwnDevice, sender: any RequestSender, creator: IntentCreator, limits: BackupUploadLimits = .standard) {
        self.init(device: device, sender: sender, creator: creator, limits: limits, cipher: Self.standardCipher)
    }

    /// A job whose sessions are encrypted by `cipher` (a test's, which may fail some).
    init(device: OwnDevice, sender: any RequestSender, creator: IntentCreator, limits: BackupUploadLimits, cipher: @escaping SessionBackupCipher) {
        self.device = device
        self.sender = sender
        reads = BackupVersionReads(creator: creator)
        self.limits = limits
        self.cipher = cipher
    }

    /// The production encryption of one session's copy (`BackupCipher` over its exported key).
    static let standardCipher: SessionBackupCipher = { item, key in
        try BackupCipher.encrypt(try SessionKeyCoding.backupPlaintext(of: item.stored), for: key)
    }

    /// The next chunk: a trust to rewrite, or the next sessions to upload.
    package func prepareChunk(_ snapshot: borrowing ReadTransaction) throws(StoreFailure) -> JobChunkPlanning<BackupUploadPlan> {
        let state = try BackupStateStore.current(in: snapshot)
        let version: KnownBackupVersion
        let publicKey: Curve25519PublicKey
        switch try BackupUploadStanding.of(state, own: device, in: snapshot) {
        case .paused:
            return .drained
        case .trustToRefresh(let trust):
            return .chunk(.refreshTrust(TrustRefresh(trust: trust, version: state.known?.version, generation: state.generation)))
        case .uploading(let known, let key):
            version = known
            publicKey = key
        }
        var items: [BackupUploadItem] = []
        for eligible in try BackupEligibility.next(limit: limits.sessionsPerChunk, generation: state.generation, in: snapshot) {
            guard let id = CryptoSessionID(eligible.session), case .found(let stored) = try InboundMegolmStore.session(id.crypto, in: snapshot)
            else {
                continue
            }
            items.append(
                BackupUploadItem(
                    eligible: eligible, stored: stored, verified: try BackupUploadVerdicts.isVerified(stored, own: device, in: snapshot)))
        }
        guard !items.isEmpty else {
            return .drained
        }
        return .chunk(.upload(BackupUploadBatch(version: version.version, generation: state.generation, publicKey: publicKey, items: items)))
    }

    /// Encrypts and puts the chunk's sessions.
    package func compute(_ plan: BackupUploadPlan) async throws(JobFailure) -> BackupUploadOutput {
        switch plan {
        case .refreshTrust(let refresh):
            return .trust(refresh)
        case .upload(let batch):
            let encrypted = try await Self.encrypt(batch, cipher: cipher)
            guard !encrypted.sessions.isEmpty else {
                Log.backup.fault("no session of an upload chunk could be encrypted for the backup; the chunk is tried again later")
                throw .classified(.localFault)
            }
            guard let version = try? BackupVersionID(batch.version.rawValue) else {
                throw .classified(.localFault)
            }
            do {
                _ = try await sender.send(
                    PutRoomKeys(version: version, request: encrypted.request), scope: device.scope,
                    options: SendOptions(priority: .maintenance, trace: TraceID.random()))
            } catch {
                switch error {
                case .rejected(.wrongRoomKeysVersion, _): return .notCurrent(batch.version, .wrongVersion)
                case .rejected(.notFound, _): return .notCurrent(batch.version, .deleted)
                default: throw .classified(error.failureClass ?? .outcomeUnknown)
                }
            }
            return .uploaded(BackupUploadReceipt(version: batch.version, generation: batch.generation, sessions: encrypted.sessions))
        }
    }

    /// Records the chunk in one short transaction.
    package func commit(_ output: BackupUploadOutput, in txn: inout WriteTransaction) throws(StoreFailure) -> JobOutcome {
        try CrashSite.reach(CrashPoint("e2ee.afterBackupChunkPutBeforeRecord"))
        switch output {
        case .trust(let refresh):
            // Worked out on the chunk's snapshot: a version read or a change of generation since makes it stale, and the
            // newer version's trust stands (the audit's C-8).
            let state = try BackupStateStore.current(in: txn)
            guard state.known?.version == refresh.version, state.generation == refresh.generation else {
                return .discardedStale
            }
            try BackupStateStore.setTrust(refresh.trust, in: &txn)
            Log.backup.info("backup trust re-evaluated: \(cases: refresh.trust)")
            return .progressed(processed: 0)
        case .notCurrent(let version, let answer):
            // The answer is about `version`: once another version is read, it says nothing about that one.
            guard try BackupStateStore.current(in: txn).known?.version == version else {
                return .discardedStale
            }
            try BackupStateStore.setTrust(.notApplicable, in: &txn)
            try reads.request(in: &txn)
            switch answer {
            case .wrongVersion:
                Log.backup.notice(
                    "backup upload to \(version.rawValue, privacy: .public) answered M_WRONG_ROOM_KEYS_VERSION; uploads pause until the version is read")
            case .deleted:
                Log.backup.notice(
                    "backup upload to \(version.rawValue, privacy: .public) answered M_NOT_FOUND (the version was deleted); uploads pause until the version is read")
            }
            return .progressed(processed: 0)
        case .uploaded(let receipt):
            let interval = Signposts.begin(.backupChunk)
            defer { interval.end() }
            let state = try BackupStateStore.current(in: txn)
            guard state.known?.version == receipt.version, state.generation == receipt.generation else {
                return .discardedStale
            }
            var marked = 0
            for uploaded in receipt.sessions
            where try BackupEligibility.markUploaded(uploaded.session, rowVersion: uploaded.rowVersion, generation: receipt.generation, in: &txn) {
                marked += 1
            }
            Log.backup.info(
                "backup upload chunk: \(receipt.sessions.count, privacy: .public) sessions uploaded, \(marked, privacy: .public) recorded")
            return .progressed(processed: receipt.sessions.count)
        }
    }

    /// The request body of a batch, encrypted off the caller's executor, with the sessions it holds: a session that could
    /// not be encrypted is neither sent nor recorded as uploaded, so it stays eligible for the next chunk (the audit's
    /// C-5: before, the receipt named every session of the batch).
    @concurrent private static func encrypt(_ batch: BackupUploadBatch, cipher: SessionBackupCipher) async throws(JobFailure) -> EncryptedUpload {
        var rooms: [JSONKey: [JSONKey: KeyBackupData]] = [:]
        var sessions: [UploadedSession] = []
        for item in batch.items {
            let ciphertext: BackupCiphertext
            do {
                ciphertext = try cipher(item, batch.publicKey)
            } catch {
                Log.backup.fault("a session could not be encrypted for the backup; left for the next chunk")
                continue
            }
            let data = BackedUpSessionData(ciphertext: ciphertext.ciphertextBase64, ephemeral: ciphertext.ephemeralBase64, mac: ciphertext.macBase64)
            guard case .object(let sessionData) = data.jsonValue() else {
                throw .classified(.localFault)
            }
            rooms[JSONKey(item.eligible.room.rawValue), default: [:]][JSONKey(item.eligible.session.rawValue)] = KeyBackupData(
                firstMessageIndex: Int64(item.stored.state.firstKnownIndex.value), forwardedCount: item.forwardedCount,
                isVerified: item.verified, sessionData: sessionData)
            sessions.append(UploadedSession(session: item.eligible.session, rowVersion: item.eligible.rowVersion))
        }
        return EncryptedUpload(
            request: PutRoomKeysRequest(rooms: JSONMap(rooms.mapValues { PutRoomKeysRequestRoomsValue(sessions: JSONMap($0)) })), sessions: sessions)
    }
}

/// Encrypts one session's backup copy for a version's public key.
typealias SessionBackupCipher = @Sendable (BackupUploadItem, Curve25519PublicKey) throws -> BackupCiphertext

/// An upload chunk's request body and the sessions it holds.
struct EncryptedUpload: Sendable {
    /// The body.
    let request: PutRoomKeysRequest
    /// The sessions encrypted into it, with the row versions they were read at.
    let sessions: [UploadedSession]
}

/// What one upload chunk does.
package enum BackupUploadPlan: Sendable {
    /// Rewrite the stored trust, which the inputs no longer support.
    case refreshTrust(TrustRefresh)
    /// Upload these sessions.
    case upload(BackupUploadBatch)
}

/// The sessions of one upload chunk with the version and generation they were read under.
package struct BackupUploadBatch: Sendable {
    /// The version.
    package let version: BackupVersion
    /// The generation.
    package let generation: BackupGeneration
    /// The version's public key.
    package let publicKey: Curve25519PublicKey
    /// The sessions.
    package let items: [BackupUploadItem]
}

/// One session of an upload chunk. Unloggable: it holds the ratchet.
package struct BackupUploadItem: Sendable, CustomReflectable {
    /// Its ID, room and row version.
    package let eligible: EligibleSession
    /// The held copy.
    package let stored: StoredInboundSession
    /// Whether it is a direct copy from a device of a verified user.
    package let verified: Bool

    /// How often the key travelled between devices before this one held it: 0 for direct and own copies, 1
    /// for anything that came another way (the chain length is not kept).
    var forwardedCount: Int64 {
        switch stored.provenance.kind {
        case .direct, .ownOutbound: 0
        case .forwarded, .historyBundle, .backup, .imported: 1
        }
    }

    /// An empty mirror: reflection shows only the type name (backbone 7.3).
    package var customMirror: Mirror { Mirror(self, children: []) }
}

/// A trust worked out for the version and generation a snapshot held.
package struct TrustRefresh: Sendable, Equatable {
    /// The trust.
    package let trust: BackupTrustCode
    /// The version it was worked out for, nil when none was known.
    package let version: BackupVersion?
    /// The generation it was worked out under.
    package let generation: BackupGeneration

    /// A refresh from its parts.
    package init(trust: BackupTrustCode, version: BackupVersion?, generation: BackupGeneration) {
        self.trust = trust
        self.version = version
        self.generation = generation
    }
}

/// What one upload chunk produced.
package enum BackupUploadOutput: Sendable {
    /// The trust to store, while the version and generation it was worked out for are current.
    case trust(TrustRefresh)
    /// The server accepted these sessions.
    case uploaded(BackupUploadReceipt)
    /// The server's current version is not this one, as the answer said.
    case notCurrent(BackupVersion, UploadVersionRefusal)
}

/// How the server said an upload's version is not its current one.
package enum UploadVersionRefusal: Sendable {
    /// `M_WRONG_ROOM_KEYS_VERSION`: another version is current.
    case wrongVersion
    /// `404 M_NOT_FOUND`: the version no longer exists (deleted by another device).
    case deleted
}

/// The sessions a `PUT` stored.
package struct BackupUploadReceipt: Sendable {
    /// The version.
    package let version: BackupVersion
    /// The generation.
    package let generation: BackupGeneration
    /// The sessions with the row versions they were read at.
    package let sessions: [UploadedSession]
}

/// One uploaded session.
package struct UploadedSession: Sendable, Hashable {
    /// The session.
    package let session: FabricCore.MegolmSessionId
    /// The row version the uploaded copy was read at.
    package let rowVersion: RowVersion
}

/// The `is_verified` rule of the upload (EI 1.27).
enum BackupUploadVerdicts {
    /// Whether `stored` is a direct copy from a device of a user this account verified (or its own trusted
    /// identity).
    static func isVerified(_ stored: StoredInboundSession, own: OwnDevice, in snapshot: borrowing ReadTransaction) throws(StoreFailure) -> Bool {
        guard case .direct = stored.provenance.kind, case .direct(.device(let device, _, _)) = try SessionProvenance(stored: stored.provenance),
            case .interned(let user) = try snapshot.identifier(of: stored.sender.user)
        else {
            return false
        }
        return try TrustGraph.deviceTrust(of: user, device: device, own: own, in: snapshot) == .verified
    }
}

/// How many sessions one chunk of the backup upload sends and records (EI 1.27, C72): the request's body and the
/// transaction recording it stay bounded however many sessions wait. Injectable so a test crosses chunk boundaries with
/// a few sessions; production uses `standard`.
package struct BackupUploadLimits: Sendable, Equatable {
    /// Sessions per chunk.
    package let sessionsPerChunk: Int

    /// Production: 100 sessions per chunk.
    package static let standard = BackupUploadLimits(sessionsPerChunk: 100)

    /// Limits of `sessionsPerChunk`, raised to one when below, so every chunk makes progress.
    package init(sessionsPerChunk: Int) {
        self.sessionsPerChunk = max(sessionsPerChunk, 1)
    }
}
