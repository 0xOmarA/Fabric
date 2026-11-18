package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import os

/// `e2ee.readBackupVersion` (EI 1.27, 1.34): reads the server's current backup version.
///
/// One remote step, `GET /room_keys/version`, on lane `.independent` (never behind a parked intent), with the
/// one idempotency key `readBackupVersion` so concurrent requests collapse into one live read. Its recording
/// transaction stores the answer with its trust in one statement: a new version advances the backup generation
/// atomically (C73, matrix-js-sdk#4534), which makes every session eligible for upload to it and pauses
/// uploads until the trust evaluated for it allows them. `M_NOT_FOUND` records that the server has no backup; a version
/// whose `auth_data` does not decode is recorded as unusable, never as no backup (the audit's Y-1).
/// Nothing here ever creates a version (C73). It is requested at acquisition, when an upload is answered
/// `M_WRONG_ROOM_KEYS_VERSION` or `M_NOT_FOUND`, when `m.key_backup` changes, and after `resetBackup` deleted the
/// version it created (`BackupVersionReads`).
///
/// ```swift
/// try kinds.register(ReadBackupVersionKind(device: own, sender: coordinator))
/// try BackupVersionReads(creator: creator).request(in: &txn)
/// ```
package struct ReadBackupVersionKind: IntentKind {
    /// `e2ee.readBackupVersion`.
    package static let id = IntentKindID("e2ee.readBackupVersion")
    /// Uploads and restores wait for the answer.
    package static let profile = RetryProfile.mustSucceed
    /// The first step.
    package static let initialStep = ReadBackupVersionStep.read
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The reading device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender

    /// A kind reading for `device` through `sender`.
    package init(device: OwnDevice, sender: any RequestSender) {
        self.device = device
        self.sender = sender
    }

    /// One read, proven by its response.
    package func placement(of step: ReadBackupVersionStep) -> StepPlacement {
        .remote(.idempotent, .response)
    }

    /// Independent of every other intent.
    package func lane(for payload: ReadBackupVersionPayload) -> Lane {
        .independent
    }

    /// The kind has no local step.
    package func runLocal(_ step: ReadBackupVersionStep, _ payload: ReadBackupVersionPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ReadBackupVersionStep, ReadBackupVersionPayload>
    {
        .failed(.localFault)
    }

    /// `GET /room_keys/version`; `M_NOT_FOUND` is the answer that no version exists.
    package func runRemote(_ step: ReadBackupVersionStep, _ payload: ReadBackupVersionPayload, trace: TraceID)
        async throws(RemoteFailure) -> BackupVersionAnswer
    {
        do {
            let received = try await sender.send(
                GetRoomKeysVersionCurrent(), scope: device.scope, options: SendOptions(priority: .visible, trace: trace))
            return .version(received.value)
        } catch {
            if case .rejected(.notFound, _) = error {
                return .noVersion
            }
            throw RemoteFailure(e2ee: error)
        }
    }

    /// Stores the answer with the trust evaluated for it.
    package func record(
        _ step: ReadBackupVersionStep, _ response: BackupVersionAnswer, _ payload: ReadBackupVersionPayload,
        in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<ReadBackupVersionStep, ReadBackupVersionPayload> {
        switch response {
        case .noVersion:
            try BackupStateStore.recordRead(.confirmedAbsent, trust: .notApplicable, in: &txn)
            Log.backup.info("backup version read: the server has none")
        case .version(let current):
            guard let version = try? BackupVersion(current.version.rawValue) else {
                Log.backup.error("backup version read: the version does not decode; recorded as untrusted absence")
                try BackupStateStore.recordRead(.confirmedAbsent, trust: .notApplicable, in: &txn)
                return .succeeded
            }
            guard let known = try? KnownBackupVersion(version: version, rawAuthData: JSONValue.object(current.authData).encoded()) else {
                Log.backup.error("backup version read: the version's auth data does not decode; recorded as unusable")
                try BackupStateStore.recordRead(.unusable(version), trust: .notApplicable, in: &txn)
                return .succeeded
            }
            let trust = try BackupTrustEvaluation.evaluate(known, algorithm: current.algorithm.wireValue, own: device, in: txn)
            let change = try BackupStateStore.recordRead(.known(known), trust: trust.code, in: &txn)
            try BackupStateStore.recordKeys(BackupKeysMark(version: version, etag: current.etag, count: current.count), in: &txn)
            Log.backup.info(
                "backup version read: \(cases: change), trust \(cases: trust.code), \(current.count, privacy: .public) keys on the server"
            )
        }
        return .succeeded
    }

    /// A definitive refusal other than `M_NOT_FOUND` ends this read; the next trigger reads again.
    package func interpret(_ rejection: ErrorCode, at step: ReadBackupVersionStep) -> RejectionMeaning {
        Log.backup.notice("backup version read rejected: \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// A read has no effect to look for: it is simply issued again.
    package func verify(_ step: ReadBackupVersionStep, _ payload: ReadBackupVersionPayload, trace: TraceID) async
        -> VerificationOutcome<BackupVersionAnswer>
    {
        .absent
    }

    /// The kind never awaits an observation.
    package func isObserved(
        _ step: ReadBackupVersionStep, _ payload: ReadBackupVersionPayload, in snapshot: borrowing ReadTransaction
    ) throws(StoreFailure) -> ObservationState {
        .notYet
    }

    /// The read is repeated as it is.
    package func resumption(of step: ReadBackupVersionStep) -> Resumption<ReadBackupVersionStep> {
        .resendCommittedBytes
    }
}

/// Creates the version read in the caller's transaction (EI 1.27).
///
/// ```swift
/// try BackupVersionReads(creator: creator).request(in: &txn)   // acquisition, m.key_backup, wrong version
/// ```
package struct BackupVersionReads: Sendable {
    /// Creates the intent.
    private let creator: IntentCreator

    /// Reads created through `creator`, whose registry holds `ReadBackupVersionKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Makes sure one version read is live; a read already live absorbs this request.
    package func request(in txn: inout WriteTransaction) throws(StoreFailure) {
        _ = try creator.insert(
            NewIntent<ReadBackupVersionKind>(
                id: IntentID.random(), payload: ReadBackupVersionPayload(), key: Self.key, source: .internalWork, dependencies: [],
                trace: TraceID.random()),
            in: &txn)
    }

    /// The one idempotency key of the read (EI 1.27).
    package static let key = IdempotencyKey(kind: ReadBackupVersionKind.id, naturalText: "readBackupVersion")
}

/// The persisted state of a version read: nothing beyond the kind itself.
///
/// JSON form `{}`.
package struct ReadBackupVersionPayload: IntentPayload {
    /// The payload.
    package init() {}

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        _ = try json.members()
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        .object(JSONObject())
    }
}

/// The steps of `e2ee.readBackupVersion`.
package enum ReadBackupVersionStep: String, IntentStep {
    /// `GET /room_keys/version` (remote).
    case read
}

/// What the version read answered.
package enum BackupVersionAnswer: Sendable {
    /// The current version.
    case version(GetRoomKeysVersionCurrentResponse)
    /// `M_NOT_FOUND`: no version exists.
    case noVersion
}
