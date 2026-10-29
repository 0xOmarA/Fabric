package import FabricAPI
package import FabricCore
internal import FabricCrypto
internal import FabricJSON
internal import FabricProtocol
package import FabricStore
package import FabricWork
package import Foundation
internal import os

/// `e2ee.shareHistory` (EI 1.30, 1.34; spec "Construction and sharing of the key bundle"): shares a room's
/// shareable history with a user Fabric invites. DC's invite intent depends on it with `mustAttemptFirst`, so a
/// bundle that fails never blocks the invite.
///
/// Steps:
/// 1. `prepare` (local): a room whose history visibility is `invited` or `joined` (or not known) gets no bundle,
///    as the spec allows. When a usable backup has not restored the room yet, `restore` runs first.
/// 2. `restore` (remote): `GET /room_keys/keys/{roomId}`, every session decrypted off the writer and held in
///    memory; then `merge` (local) runs once per 250 sessions, each in its own transaction, and the last marks the
///    room restored, so the bundle holds what the backup holds without a long writer transaction
///    (`ShareHistoryRestore`; EI 1.27, C72).
/// 3. `build` (local): the `RoomKeyBundle` of shareable sessions (others `withheld` with
///    `m.history_not_shared`), encrypted as an attachment and kept in the sealed payload.
/// 4. `upload` (remote): the ciphertext from a staging file, `POST /media/v3/upload`; its record tracks the
///    invitee's device list and prepares the query.
/// 5. `query` (remote): `/keys/query` for the invitee; its record applies the list and queues the Olm-encrypted
///    `m.room_key_bundle` (with `sender_device_keys`, `OlmEnvelope`) only to the invitee's devices cross-signed by
///    their owner, never to any other (spec MUST), claiming Olm sessions first where none exists.
///
/// Profile `userVisible`, lane `.independent`.
///
/// ```swift
/// try kinds.register(
///     ShareHistoryKind(device: own, sender: coordinator, facts: dc, staging: paths.staging, readers: readers,
///                      decryption: ingest.decryption, creator: creator))
/// let share = try HistorySharing(creator: creator).share(room, with: bob, in: &txn)
/// ```
package struct ShareHistoryKind: IntentKind {
    /// `e2ee.shareHistory`.
    package static let id = IntentKindID("e2ee.shareHistory")
    /// The user is inviting someone.
    package static let profile = RetryProfile.userVisible
    /// The first step.
    package static let initialStep = ShareHistoryStep.prepare
    /// It never waits for the user.
    package static let userParking = UserParking.never
    /// Independent (EI 1.34).
    package static let permittedLanes: Set<LaneKind> = [.independent]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly
    /// The bundle notice's event type.
    package static let bundleType = "m.room_key_bundle"

    /// This device.
    private let device: OwnDevice
    /// The request coordinator.
    private let sender: any RequestSender
    /// DC's room facts.
    private let facts: any RoomFactsSource
    /// The folder the ciphertext is staged in for its upload.
    private let staging: URL
    /// The room's restore: its fetch, decryption and merges.
    private let restore: ShareHistoryRestore
    /// How many copies one merge step of the restore merges: the full restore's limits by default (EI 1.27). Read
    /// from the restore itself, so a test pins the count the merges use rather than a copy of it.
    package var restoreLimits: BackupRestoreLimits { restore.limits }
    /// Creates the claim, device-list and to-device intents.
    private let creator: IntentCreator

    /// A kind sharing for `device` through `sender`, reading `facts`, staging uploads in `staging`, restoring
    /// with the opening key read through `readers` and merging through `decryption` `restoreLimits.sessionsPerCommit`
    /// copies per step, and creating intents through `creator`.
    package init(
        device: OwnDevice, sender: any RequestSender, facts: any RoomFactsSource, staging: URL, readers: ReaderPool,
        decryption: DecryptionService, creator: IntentCreator, restoreLimits: BackupRestoreLimits = .standard
    ) {
        self.device = device
        self.sender = sender
        self.facts = facts
        self.staging = staging
        restore = ShareHistoryRestore(
            limits: restoreLimits, device: device, sender: sender, readers: readers, decryption: decryption,
            fetches: ShareRestoreFetches())
        self.creator = creator
    }

    /// `prepare`, `merge` and `build` are local; the others are requests.
    package func placement(of step: ShareHistoryStep) -> StepPlacement {
        switch step {
        case .prepare, .merge, .build: .local(.ordinary)
        case .restore, .query: .remote(.idempotent, .response)
        case .upload: .remote(.requiresVerification, .response)
        }
    }

    /// Independent of every other intent.
    package func lane(for payload: ShareHistoryPayload) -> Lane {
        .independent
    }

    /// Checks visibility and the restore, merges a batch of the restore, or builds the bundle.
    package func runLocal(_ step: ShareHistoryStep, _ payload: ShareHistoryPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<ShareHistoryStep, ShareHistoryPayload>
    {
        switch step {
        case .prepare:
            guard try sharesHistory(payload.room, in: txn) else {
                Log.crypto.info("history not shared: the room's history visibility does not allow it")
                return .succeeded
            }
            return try restorePending(payload.room, in: txn) ? .next(.restore, payload) : .next(.build, payload)
        case .build:
            guard let built = try BundleBuilder.build(room: payload.room, nid: try txn.intern(payload.room), in: txn) else {
                Log.crypto.info("history not shared: no session of the room is held")
                return .succeeded
            }
            Log.crypto.info("history bundle built: \(built.roomKeys, privacy: .public) shared, \(built.withheld, privacy: .public) withheld")
            return .next(.upload, payload.at(.built(built)))
        case .merge:
            guard case .restoring(let progress) = payload.stage else {
                return .failed(.localFault)
            }
            return try restore.merge(progress, of: payload, in: &txn)
        case .restore, .upload, .query:
            return .failed(.localFault)
        }
    }

    /// Issues the step's request.
    package func runRemote(_ step: ShareHistoryStep, _ payload: ShareHistoryPayload, trace: TraceID) async throws(RemoteFailure)
        -> ShareHistoryResponse
    {
        let options = SendOptions(priority: .userInitiated, trace: trace)
        switch (step, payload.stage) {
        case (.restore, _):
            return .restored(try await restore.fetch(payload.room, options: options))
        case (.upload, .built(let built)):
            return .uploaded(try await upload(built, trace: trace, options: options))
        case (.query, .querying(_, let query)):
            do {
                let received = try await sender.send(DeviceKeysQuery(users: [query.user]), scope: device.scope, options: options)
                let validation: ListValidation =
                    switch received.serverDate {
                    case .known(let instant): .at(instant)
                    case .confirmedAbsent, .unknown, .unavailable: .never
                    }
                return .devices(received.value, validation)
            } catch {
                throw RemoteFailure(e2ee: error)
            }
        case (.prepare, _), (.merge, _), (.build, _), (.upload, _), (.query, _):
            throw .classified(.localFault)
        }
    }

    /// Records the step's response.
    package func record(
        _ step: ShareHistoryStep, _ response: ShareHistoryResponse, _ payload: ShareHistoryPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<ShareHistoryStep, ShareHistoryPayload> {
        switch (response, payload.stage) {
        case (.restored(let outcome), _):
            return restore.fetched(outcome, for: payload)
        case (.uploaded(let url), .built(let built)):
            let tracker = DeviceTracker(creator: creator)
            let nid = try txn.intern(payload.invitee)
            try tracker.track([payload.invitee], in: &txn)
            try tracker.markDirty([payload.invitee], in: &txn)
            guard case .found(let tracked) = try TrackedUserStore.user(nid, in: txn) else {
                return .failed(.localFault)
            }
            let query = PendingQuery(nid: nid, user: payload.invitee, generation: tracked.generation)
            return .next(.query, payload.at(.querying(UploadedBundle(url: url, encryption: built.encryption), query)))
        case (.devices(let result, let validation), .querying(let uploaded, let query)):
            _ = try DeviceQueryApplication.apply(result, to: [query], validation: validation, in: &txn)
            try queueNotices(uploaded, room: payload.room, invitee: payload.invitee, in: &txn)
            return .succeeded
        case (.uploaded, _), (.devices, _):
            return .failed(.localFault)
        }
    }

    /// A definitive refusal ends the share; the invite goes ahead without history.
    package func interpret(_ rejection: ErrorCode, at step: ShareHistoryStep) -> RejectionMeaning {
        Log.crypto.notice("history share rejected at \(step.rawValue, privacy: .public): \(rejection.rawValue, privacy: .public)")
        return .failure
    }

    /// An upload whose outcome is unknown is issued again (an orphaned copy costs only storage); reads are
    /// repeated.
    package func verify(_ step: ShareHistoryStep, _ payload: ShareHistoryPayload, trace: TraceID) async -> VerificationOutcome<ShareHistoryResponse> {
        .absent
    }

    /// The kind never awaits an observation.
    package func isObserved(_ step: ShareHistoryStep, _ payload: ShareHistoryPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// Every request is rebuilt from the committed payload as it is.
    package func resumption(of step: ShareHistoryStep) -> Resumption<ShareHistoryStep> {
        .resendCommittedBytes
    }

    /// Whether the room's history visibility lets its history be shared (`shared`, `world_readable`, or the
    /// spec default `shared` when the state event is absent).
    private func sharesHistory(_ room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        switch try facts.historyVisibility(of: room, in: txn) {
        case .known(.shared), .known(.worldReadable), .confirmedAbsent: true
        case .known(.invited), .known(.joined), .known(.unknown), .unknown, .unavailable: false
        }
    }

    /// Whether a usable backup has not restored `room` yet.
    private func restorePending(_ room: RoomId, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        let state = try BackupStateStore.current(in: txn)
        guard let version = state.known, try BackupKeys.openingKey(for: version, in: txn) != nil else {
            return false
        }
        guard case .interned(let nid) = try txn.lookup(room) else {
            return false
        }
        return try RestoreProgressStore.state(of: nid, version: version.version, in: txn) != .done
    }

    /// Writes the ciphertext to a staging file and uploads it.
    private func upload(_ built: BuiltBundle, trace: TraceID, options: SendOptions) async throws(RemoteFailure) -> MxcUri {
        let file = staging.appending(path: "history-bundle-\(trace.description).bin", directoryHint: .notDirectory)
        defer { try? FileManager.default.removeItem(at: file) }
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            try Data(built.ciphertext).write(to: file)
        } catch {
            throw .classified(.storageTransient)
        }
        do {
            let received = try await sender.send(
                UploadContent(file: StagedFile(url: file, byteCount: UInt64(built.ciphertext.count))), scope: device.scope, options: options)
            return received.value.contentUri
        } catch {
            throw RemoteFailure(e2ee: error)
        }
    }

    /// Queues the bundle notice to the invitee's cross-signed devices, claiming Olm sessions first.
    private func queueNotices(_ uploaded: UploadedBundle, room: RoomId, invitee: UserId, in txn: inout WriteTransaction) throws(StoreFailure) {
        let recipients = try HistoryRecipients.crossSigned(invitee, in: txn)
        guard !recipients.isEmpty else {
            Log.crypto.notice("history bundle not sent: the invitee has no device cross-signed by its owner")
            return
        }
        let claims = try OlmChannels(creator: creator).claim(try OlmChannels.withoutSession(recipients, in: txn), in: &txn)
        let content = RoomKeyBundleContent(roomId: room, file: EncryptedFileCoding.file(for: uploaded.encryption, at: uploaded.url))
        guard let type = try? EventType(Self.bundleType) else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.room_key_bundle is not an event type"))
        }
        try ToDeviceOutbox(creator: creator).sendEncrypted(
            type: type, content: content.jsonValue(), to: recipients,
            dependencies: claims.map { IntentDependency(target: $0, kind: .mustAttemptFirst) }, in: &txn)
        Log.crypto.info("history bundle notice queued for \(recipients.count, privacy: .public) devices")
    }
}

/// What a history share's request answered.
package enum ShareHistoryResponse: Sendable {
    /// The room's backed-up sessions, decrypted and held, or why there are none.
    case restored(ShareRestoreFetch)
    /// The bundle's media URI.
    case uploaded(MxcUri)
    /// The invitee's device list.
    case devices(DeviceKeysQueryResult, ListValidation)
}

/// Creates history shares (EI 1.30): DC's invite intent depends on the returned intent with `mustAttemptFirst`.
///
/// ```swift
/// let share = try HistorySharing(creator: creator).share(room, with: bob, in: &txn)
/// ```
package struct HistorySharing: Sendable {
    /// Creates the intents.
    private let creator: IntentCreator

    /// Shares created through `creator`, whose registry holds `ShareHistoryKind`.
    package init(creator: IntentCreator) {
        self.creator = creator
    }

    /// Creates the share of `room`'s history with `invitee`; returns its intent.
    package func share(_ room: RoomId, with invitee: UserId, in txn: inout WriteTransaction) throws(StoreFailure) -> IntentID {
        let id = IntentID.random()
        let insertion = try creator.insert(
            NewIntent<ShareHistoryKind>(
                id: id, payload: ShareHistoryPayload(room: room, invitee: invitee, stage: .planned),
                key: IdempotencyKey(kind: ShareHistoryKind.id, naturalText: "\(room.rawValue)|\(invitee.rawValue)|\(id.description)"),
                source: .internalWork, dependencies: [], trace: TraceID.random()),
            in: &txn)
        switch insertion {
        case .inserted(let created), .alreadyPresent(let created), .alreadyLive(let created): return created
        }
    }
}
