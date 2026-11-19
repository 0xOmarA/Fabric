package import FabricAPI
package import FabricCore
package import FabricStore
package import FabricWork

/// `e2ee.identityOperation` (EI 1.28, 1.34; C67, C71, C73): the journaled identity operations of
/// `IdentityOperationKind`, one intent each on `.serial(.accountSecurity)`, the one `userInteractive` lane that
/// admits a kind parking for the user (UIA, a secret-storage entry Fabric cannot decode; lint L13).
///
/// The kind walks the operation's program (`OperationProgram`) one request at a time: a local `plan` step enters
/// each phase (planning its patches and freezing its bytes from the payload's facts and the sealed material),
/// remote steps issue exactly one request each, and `record` decides in the recording transaction. Secret
/// storage is written only through `SecretStorageEditing` with the typed patches of EI 1.25: `fetch` reads the
/// latest copy, `merge` freezes the content, `put` sends it once and `verify` reads it back.
///
/// Resumption is the heart of the design: a `put` (or a frozen `merge`) and a backup-version write never resend
/// their bytes after a failure, a restart or a handover; they rebase to `resume`, which returns to the check the
/// phase resumes from (`resetIdentity` steps 6, 7 and 9 return to steps 5 and 8, so a precondition is never
/// skipped, attacks R1-B7, R2-INTEGRITY-10) or fetches the document again when the precondition lives in the
/// patch. Reads and the identity upload (identical bytes, T4) are simply sent again.
///
/// Crash points (debug builds, EI 4.3): `e2ee.afterIdentityStep(k)` is reached after each `put` of journal step
/// k (a write whose response is then lost) and before the first request after step k committed;
/// `e2ee.afterCompensationStep(k)` likewise for compensation step k.
///
/// ```swift
/// let context = IdentityOperationContext(device: own, sender: coordinator, editing: editor, backupJobs: jobs,
///                                        progress: BackupRowWaiter(readers: readers, feed: feed, time: time), creator: creator)
/// try kinds.register(IdentityOperationsKind(context: context))
/// ```
package struct IdentityOperationsKind: IntentKind {
    /// `e2ee.identityOperation`.
    package static let id = IntentKindID("e2ee.identityOperation")
    /// The user started it and its steps must eventually finish or end typed.
    package static let profile = RetryProfile.mustSucceed
    /// Every operation starts by planning its first phase.
    package static let initialStep = IdentityOperationStep.plan
    /// UIA and undecodable secret-storage entries wait for the user.
    package static let userParking = UserParking.mayPark
    /// The account-security lane only.
    package static let permittedLanes: Set<LaneKind> = [.accountSecurity]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// What the steps send through and record into.
    let context: IdentityOperationContext

    /// A kind running with `context`.
    package init(context: IdentityOperationContext) {
        self.context = context
    }

    /// Local steps plan, authenticate, merge, wait, resume and finish; `merge` and `drain` freeze the next
    /// request's bytes or wait on the backup jobs, so they run only when that request can go at once. Remote
    /// steps are single requests confirmed by their responses (the read-backs are steps of their own); a backup
    /// version write is not idempotent, so a possibly sent one is never repeated blindly.
    package func placement(of step: IdentityOperationStep) -> StepPlacement {
        switch step {
        case .plan, .authenticate, .resume, .finish: .local(.ordinary)
        case .merge, .drain: .local(.freezesRequest)
        case .publish, .query, .fetch, .put, .verify, .sign, .backupRead: .remote(.idempotent, .response)
        case .backupWrite: .remote(.requiresVerification, .response)
        }
    }

    /// `.serial(.accountSecurity)`.
    package func lane(for payload: IdentityOperationPayload) -> Lane {
        .serial(.accountSecurity)
    }

    /// Runs a local step (`OperationLocalSteps`).
    package func runLocal(_ step: IdentityOperationStep, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload>
    {
        try OperationLocalSteps(context: context).run(step, payload, in: &txn)
    }

    /// Issues the one request of a remote step (`OperationRemoteSteps`).
    package func runRemote(_ step: IdentityOperationStep, _ payload: IdentityOperationPayload, trace: TraceID) async throws(RemoteFailure)
        -> IdentityOperationResponse
    {
        try await OperationRemoteSteps(context: context).run(step, payload, trace: trace)
    }

    /// Records a response (`OperationRecording`).
    package func record(
        _ step: IdentityOperationStep, _ response: IdentityOperationResponse, _ payload: IdentityOperationPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<IdentityOperationStep, IdentityOperationPayload> {
        try OperationRecording(context: context).record(step, response, payload, in: &txn)
    }

    /// An operation whose journal recorded its end (a precondition that did not hold, `concurrentEditing`,
    /// `consentRequired`) is finished: the journal row shows that end until the user dismisses it, and the user's
    /// next step is a new operation (entering a key, `resetBackup` with consent), so the intent is handed to its
    /// owner and removed instead of blocking `.serial(.accountSecurity)` as a failed head (C54) that nothing retries.
    /// A failure before the journal ended (a request refused for good, a local fault) stays with the user, whose
    /// retry resumes the journal.
    package func failing(_ payload: IdentityOperationPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        guard case .row(_, .ended) = try IdentityJournal.status(of: payload.operation, in: txn) else {
            return .awaitsUser
        }
        return .handledByOwner(discarding: [])
    }

    /// Every definitive rejection the request layer did not turn into a response is a failure the user sees.
    package func interpret(_ rejection: ErrorCode, at step: IdentityOperationStep) -> RejectionMeaning {
        .failure
    }

    /// A possibly sent backup-version write is never confirmed by guessing: it rebases to `resume`, which reads
    /// the version again (EI 1.27: a lost create response is found by its public key).
    package func verify(_ step: IdentityOperationStep, _ payload: IdentityOperationPayload, trace: TraceID) async
        -> VerificationOutcome<IdentityOperationResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: IdentityOperationStep, _ payload: IdentityOperationPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Writes rebase to `resume`; reads, the identity upload and the signature upload resend their bytes.
    package func resumption(of step: IdentityOperationStep) -> Resumption<IdentityOperationStep> {
        switch step {
        case .put, .merge, .backupWrite: .rebaseFrom(.resume)
        case .plan, .authenticate, .publish, .query, .fetch, .verify, .sign, .backupRead, .drain, .resume, .finish: .resendCommittedBytes
        }
    }

    /// `drain` waits on the backup jobs' rows (EI 1.27 `resetBackup` steps 1 and 3), pauses before `enableBackup`
    /// reads `m.megolm_backup.v1` again for a concurrent winner's key (step 6), or waits until no upload of this
    /// device's keys is in flight before its signature is planned (EI 1.12).
    package func awaitReadiness(for step: IdentityOperationStep, _ payload: IdentityOperationPayload) async {
        guard case .drain = step, case .main(let index) = payload.position else {
            return
        }
        let program = OperationProgram.steps(for: payload.kind)
        guard program.indices.contains(index) else {
            return
        }
        switch program[index].phase {
        case .awaitRestore:
            if case .some(.version(let old)) = payload.facts.backup.before {
                _ = await context.progress.awaitRestore(of: old.version)
            }
        case .awaitUploads:
            if case .some(.ours(let adopted)) = payload.facts.backup.winner {
                _ = await context.progress.awaitUploadDrain(to: adopted, own: context.device)
            }
        case .check(.winnerKey):
            await context.progress.awaitSyncedBackupKeyChange(within: context.winnerKeyWait.pause)
        case .check(.publication), .check(.masterStillOurs), .check(.switchConfirmed):
            await context.progress.pause(for: PublicationReads.pause(after: payload.facts.publication.looks))
        case .signDevice:
            await context.progress.awaitDeviceKeyUpload()
        case .prepareIdentity, .prepareSecretStorage, .prepareBackup, .publishIdentity, .check, .patches, .signBackup, .createBackup,
            .deleteBackup, .adoptBackup, .finish:
            return
        }
    }

    /// Only the parked UIA prompt is editable in place: its reply rewrites the authentication, and its cancel
    /// discards an operation that has changed nothing on the server (EI 1.28: after step 2 the operation only
    /// rolls forward or compensates). Every other step may follow a write.
    package func editability(at step: IdentityOperationStep) -> Editability {
        switch step {
        case .authenticate: .inPlace
        case .plan, .publish, .query, .fetch, .merge, .put, .verify, .sign, .backupRead, .backupWrite, .drain, .resume, .finish: .bytesFrozen
        }
    }
}

/// What `e2ee.identityOperation`'s steps send through and record into.
package struct IdentityOperationContext: Sendable {
    /// This device.
    package let device: OwnDevice
    /// The request coordinator.
    package let sender: any RequestSender
    /// DC's shared-document sub-steps for secret storage.
    package let editing: any SecretStorageEditing
    /// W8.3's version record and restore starter.
    package let backupJobs: any BackupVersionRecording
    /// The waits on W8.3's rows, the synced backup key and this device's key upload.
    package let progress: any BackupProgressWaiting
    /// Creates the own device-list query after the identity changed (its registry holds `QueryKeysKind`).
    package let creator: IntentCreator
    /// How long and how often `enableBackup` looks for a concurrent winner's key before it ends
    /// `backupKeyUnavailable` (EI 1.27).
    package let winnerKeyWait: WinnerKeyWait
    /// Where a confirmed `m.key_backup` toggle is marked, so a sync answer issued before it does not turn it back; the
    /// same object the account's `BackupPreferences` reads.
    package let backupToggles: BackupToggleConfirmations

    /// A context from its parts; the winner's key is awaited with `winnerKeyWait`, `.standard` unless a test
    /// shortens it.
    package init(
        device: OwnDevice, sender: any RequestSender, editing: any SecretStorageEditing, backupJobs: any BackupVersionRecording,
        progress: any BackupProgressWaiting, creator: IntentCreator, winnerKeyWait: WinnerKeyWait = .standard,
        backupToggles: BackupToggleConfirmations = BackupToggleConfirmations()
    ) {
        self.device = device
        self.sender = sender
        self.editing = editing
        self.backupJobs = backupJobs
        self.progress = progress
        self.creator = creator
        self.winnerKeyWait = winnerKeyWait
        self.backupToggles = backupToggles
    }
}

/// How `enableBackup` waits for the key of a version another device created (EI 1.27 "Creating a version"): the
/// winner stores its key in `m.megolm_backup.v1` only after its own read-back found its version current, so a
/// loser that reads the document at once may find no copy that opens the winner's version. The loser reads it
/// again after each pause (which ends early when sync stores a changed copy), `looks` reads in all, and only then
/// ends `backupKeyUnavailable`.
package struct WinnerKeyWait: Sendable, Hashable {
    /// Two seconds a pause, fifteen reads: the winner's key write is a few requests after its create, so half a
    /// minute covers a slow server, and a winner that never stores its key (a client that keeps it elsewhere)
    /// costs the user no more than that before they are asked for it.
    package static let standard = WinnerKeyWait(pause: .seconds(2), looks: 15)

    /// The longest pause between two reads.
    package let pause: Duration
    /// The reads of the document before the operation gives up; at least one.
    package let looks: Int64

    /// A wait of `looks` reads, at most `pause` apart; fewer than one read is read as one.
    package init(pause: Duration, looks: Int64) {
        self.pause = pause
        self.looks = max(1, looks)
    }
}

/// The steps of `e2ee.identityOperation`.
package enum IdentityOperationStep: String, IntentStep {
    /// Local: enter the current phase.
    case plan
    /// Local: parked for the user's UIA answer.
    case authenticate
    /// Remote: `POST /keys/device_signing/upload`.
    case publish
    /// Remote: `POST /keys/query` for the own keys.
    case query
    /// Remote: `GET` a secret-storage document.
    case fetch
    /// Local: merge the current patch onto the fetched copy and freeze the content.
    case merge
    /// Remote: `PUT` the frozen content once.
    case put
    /// Remote: `GET` the document again and check the patch's effect.
    case verify
    /// Remote: `POST /keys/signatures/upload` with this device's signature.
    case sign
    /// Remote: `GET /room_keys/version`.
    case backupRead
    /// Remote: create, update or delete a backup version.
    case backupWrite
    /// Local: wait for the backup jobs or this device's key upload, then continue.
    case drain
    /// Local: where a possibly sent write resumes.
    case resume
    /// Local: drop the material and end.
    case finish
}

/// What a remote step of `e2ee.identityOperation` received.
package enum IdentityOperationResponse: Sendable {
    /// The identity upload was accepted.
    case published
    /// The identity upload was answered with a UIA challenge.
    case challenged(UIAChallenge)
    /// The own `/keys/query` answer.
    case keys(DeviceKeysQueryResult)
    /// A document's latest copy.
    case document(DocumentCopy)
    /// The frozen content was written.
    case written
    /// The signature upload's outcome.
    case signature(SignatureUploadOutcome)
    /// The current backup version.
    case version(VersionRead)
    /// A backup version was created.
    case created(BackupVersionID)
    /// A version's auth data was updated.
    case versionUpdated
    /// A version was deleted (or was already gone).
    case deleted
}
