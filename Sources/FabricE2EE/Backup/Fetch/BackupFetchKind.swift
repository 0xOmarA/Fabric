package import FabricAPI
package import FabricCore
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.backupFetch` (EI 1.27, 1.34): fetches one session from the backup on demand, for an undecryptable
/// event in the focused room or a notify candidate, so even the agent can show a notification's content.
///
/// Steps: `fetch` (remote) issues `GET /room_keys/keys/{roomId}/{sessionId}?version=v` and stores the answer
/// in the payload; `settle` (local) decrypts and merges the copy (`BackupImport`) or, when the backup holds
/// none, classifies the events waiting for the session again, which then get a key request (EI 1.22). Splitting
/// the two lets `KeyBackupStatus` report the session as awaiting the backup exactly while the fetch is
/// outstanding. It runs on its own lane, so it preempts the full restore, also when the held copy is ratcheted
/// past the needed index (matrix-rust-sdk#3446). Profile `userVisible`, either owner. An answer that the version is no
/// longer current (`M_WRONG_ROOM_KEYS_VERSION`) makes the version be read again, its trust unknown until then, as the
/// full restore does (C73; the audit's C-12: before, it read as "not in the backup" and nothing read the version).
///
/// ```swift
/// try kinds.register(BackupFetchKind(device: own, sender: coordinator, decryption: ingest.decryption, creator: creator))
/// try BackupFetches(creator: creator).ensure(session, room: room, in: &txn)
/// ```
package struct BackupFetchKind: IntentKind {
    /// `e2ee.backupFetch`.
    package static let id = IntentKindID("e2ee.backupFetch")
    /// The user is looking at the event, or about to be notified of it.
    package static let profile = RetryProfile.userVisible
    /// The first step.
    package static let initialStep = BackupFetchStep.fetch
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// The inbound merge and late keys.
    private let decryption: DecryptionService
    /// Creates the version read after a wrong-version answer.
    private let reads: BackupVersionReads

    /// A kind fetching for `device` through `sender`, merging through `decryption`; `creator`'s registry holds
    /// `ReadBackupVersionKind`.
    package init(device: OwnDevice, sender: any RequestSender, decryption: DecryptionService, creator: IntentCreator) {
        self.device = device
        self.sender = sender
        self.decryption = decryption
        reads = BackupVersionReads(creator: creator)
    }

    /// `fetch` is a read proven by its response; `settle` is local.
    package func placement(of step: BackupFetchStep) -> StepPlacement {
        switch step {
        case .fetch: .remote(.idempotent, .response)
        case .settle: .local(.ordinary)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: BackupFetchPayload) -> Lane {
        .independent
    }

    /// Merges the fetched copy, or classifies the waiting events again when the backup holds none.
    package func runLocal(_ step: BackupFetchStep, _ payload: BackupFetchPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<BackupFetchStep, BackupFetchPayload>
    {
        guard case .settle = step, case .answered(let answer) = payload.stage else {
            return .failed(.localFault)
        }
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known, version.version == payload.version, let key = try BackupKeys.openingKey(for: version, in: txn) else {
            try BackupReclassification.backupSettled(session: payload.session, decryption: decryption, in: &txn)
            return .succeeded
        }
        switch answer {
        case .notInBackup:
            try BackupReclassification.backupSettled(session: payload.session, decryption: decryption, in: &txn)
            Log.backup.info("backup fetch: the backup does not hold the session")
        case .wrongVersion:
            try BackupStateStore.setTrust(.notApplicable, in: &txn)
            try reads.request(in: &txn)
            try BackupReclassification.backupSettled(session: payload.session, decryption: decryption, in: &txn)
            Log.backup.notice("backup fetch answered M_WRONG_ROOM_KEYS_VERSION; the version is read again")
        case .copy(let data):
            let restored = RestoredSession(
                session: payload.session, outcome: BackupSessionDecryption.decrypt(data, filedAs: payload.session, with: key), data: data)
            let counts = try BackupImport(decryption: decryption).apply(
                [restored], room: try txn.intern(payload.room), version: version.version, generation: state.generation, in: &txn)
            if counts.imported == 0 {
                try BackupReclassification.backupSettled(session: payload.session, decryption: decryption, in: &txn)
            }
            Log.backup.info("backup fetch: \(counts.imported, privacy: .public) imported, \(counts.rejected, privacy: .public) refused")
        }
        return .succeeded
    }

    /// `GET /room_keys/keys/{roomId}/{sessionId}`; `M_NOT_FOUND` means the backup does not hold the session, and
    /// `M_WRONG_ROOM_KEYS_VERSION` that the version fetched from is no longer the current one.
    package func runRemote(_ step: BackupFetchStep, _ payload: BackupFetchPayload, trace: TraceID) async throws(RemoteFailure)
        -> BackupFetchAnswer
    {
        guard case .fetch = step, let version = try? BackupVersionID(payload.version.rawValue) else {
            throw .classified(.localFault)
        }
        do {
            let received = try await sender.send(
                GetRoomKeyBySessionId(roomId: payload.room, sessionId: payload.session.rawValue, version: version), scope: device.scope,
                options: SendOptions(priority: .userInitiated, trace: trace))
            return .copy(received.value)
        } catch {
            switch error {
            case .rejected(.notFound, _): return .notInBackup
            case .rejected(.wrongRoomKeysVersion, _): return .wrongVersion
            case .connectivity, .outcomeUnknown, .rateLimited, .serverUnavailable, .authentication, .interactiveAuthRequired, .rejected,
                .protocolViolation, .cancelled, .localFault:
                throw RemoteFailure(e2ee: error)
            }
        }
    }

    /// Keeps the answer for `settle`.
    package func record(_ step: BackupFetchStep, _ response: BackupFetchAnswer, _ payload: BackupFetchPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<BackupFetchStep, BackupFetchPayload>
    {
        .next(.settle, payload.at(.answered(response)))
    }

    /// A definitive refusal ends the fetch; the waiting events keep their reason until the next trigger.
    package func interpret(_ rejection: ErrorCode, at step: BackupFetchStep) -> RejectionMeaning {
        Log.backup.notice("backup fetch rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// A read has no effect to look for: it is simply issued again.
    package func verify(_ step: BackupFetchStep, _ payload: BackupFetchPayload, trace: TraceID) async -> VerificationOutcome<BackupFetchAnswer> {
        .absent
    }

    /// The kind never awaits an observation.
    package func isObserved(_ step: BackupFetchStep, _ payload: BackupFetchPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The read is repeated as it is.
    package func resumption(of step: BackupFetchStep) -> Resumption<BackupFetchStep> {
        .resendCommittedBytes
    }
}

/// Creates on-demand fetches (EI 1.27): the focused room's undecryptable events and the notify candidates.
///
/// ```swift
/// try BackupFetches(creator: creator).ensure(session, room: room, in: &txn)
/// ```
package struct BackupFetches: Sendable {
    /// Creates the intents.
    private let creator: IntentCreator

    /// Fetches created through `creator`, whose registry holds `BackupFetchKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Fetches `session` of `room` from the current backup unless no usable backup exists or a fetch of it is
    /// already live; returns whether a fetch is now outstanding.
    @discardableResult
    package func ensure(_ session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known, state.preference != .disabled, try BackupKeys.openingKey(for: version, in: txn) != nil else {
            return false
        }
        _ = try creator.insert(
            NewIntent<BackupFetchKind>(
                id: IntentID.random(), payload: BackupFetchPayload(session: session, room: room, version: version.version, stage: .planned),
                key: Self.key(for: session), source: .internalWork, dependencies: [], trace: TraceID.random()),
            in: &txn)
        return true
    }

    /// Starts the fetch of `session` of `room` once per backup version (`backup_fetch_asked`): for an undecryptable message
    /// whose key the restore did not bring (the restore passed its room, or another device added the key to the backup
    /// later). Nothing starts when the Mac holds no key that opens the current version, or when a fetch of the session
    /// was started against it before, whatever it answered; transient failures are retried by the fetch itself. A session
    /// the backup held no key for is asked again by `BackupFetchRetries` at the pace `BackupFetchPace` sets, so later
    /// messages of the session never ask twice; a copy the backup holds but that is refused leaves its messages showing
    /// `backupCopyUnusable`, which nothing asks again for that version. Returns whether a fetch started now.
    @discardableResult
    package func ensureOnce(_ session: MegolmSessionId, room: RoomId, in txn: inout WriteTransaction) throws(StoreFailure) -> Bool {
        guard let version = try unasked(session, in: txn) else {
            return false
        }
        try txn.execute(AskedInsert.insert, Parameters(session.rawValue, version), effect: .bookkeeping)
        return try ensure(session, room: room, in: &txn)
    }

    /// Whether `ensureOnce` would start a fetch of `session` now, writing nothing (the bound on fetched history's asks,
    /// `HistoryKeyRequests`, queues only what would be asked).
    func wouldStart(_ session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        try unasked(session, in: txn) != nil
    }

    /// The current backup version's ID when a fetch of `session` may start against it: a key that opens it is held, the
    /// backup is not turned off, and no fetch of the session was started against it before.
    private func unasked(_ session: MegolmSessionId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> String? {
        let state = try BackupStateStore.current(in: txn)
        guard creator.registers(BackupFetchKind.self), let version = state.known, state.preference != .disabled,
            try BackupKeys.openingKey(for: version, in: txn) != nil, try txn.query(AskedProbe.probe, Parameters(session.rawValue, version.version.rawValue)).first == nil
        else {
            return nil
        }
        return version.version.rawValue
    }

    /// The idempotency key of the fetch of `session`: one live fetch per session.
    package static func key(for session: MegolmSessionId) -> IdempotencyKey {
        IdempotencyKey(kind: BackupFetchKind.id, naturalText: session.rawValue)
    }
}

/// Whether a fetch of one session was started against one version.
private enum AskedProbe: StoreQuery {
    /// The probe.
    case probe

    /// The session and the version.
    typealias Bindings = Parameters<String, String>
    /// One when it was.
    typealias Row = Int64

    /// The SQL.
    var sql: StaticString { "SELECT 1 FROM backup_fetch_asked WHERE session_id = ? AND version = ?" }

    /// Runs per undecryptable message.
    var heat: StatementHeat { .hot }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}

/// Records that a fetch of one session was started against one version.
private enum AskedInsert: StoreStatement {
    /// Insert.
    case insert

    /// The session and the version.
    typealias Bindings = Parameters<String, String>

    /// The SQL.
    var sql: StaticString { "INSERT OR IGNORE INTO backup_fetch_asked (session_id, version) VALUES (?, ?)" }

    /// `e2ee`.
    var module: SchemaModuleID { .e2ee }
}
