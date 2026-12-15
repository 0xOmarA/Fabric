package import FabricAPI
package import FabricCore
package import FabricStore
package import FabricWork

/// `sync.sendRoomEvent` (DC 12.1, 12.4, 12.5): every room event Fabric sends, in queue order on the room's lane
/// (or a call's signalling lane, or the room's verification lane for EI's in-room verification events), with its
/// media uploads as steps of the same item.
///
/// | Step | Placement | Does |
/// |------|-----------|------|
/// | `prepare` | local | size check (content plus envelope under 65,536 bytes), resolves a pending target's event |
/// | `awaitPrerequisites` | local, readiness-gated | own join observed, encryption known, members complete and custody mirror writable for an encrypted room, through `RoomFactsSource`; waits without writing until a commit can change the answer |
/// | `fetchEncryptionState` | remote read | `GET /state/m.room.encryption/` (C86) |
/// | `fetchMembers` | remote read | `GET /members?at=` (C17) |
/// | `checkLimits` | local | `m.upload.size` before any byte moves (C91) |
/// | `createMedia`, `uploadThumbnail`, `uploadFile` | remote | the staged ciphertext as-is for an encrypted room, decrypted into a 0600 temporary file for one confirmed unencrypted (C94); a server answering `create` with `M_UNRECOGNIZED` gets `POST /upload` for each part (ES 1.3.8); an expired media ID is replaced once (R181) |
/// | `prepareShares` | local, readiness-gated | EI's `prepareShares`; waits as EI's recheck says |
/// | `encrypt` / `freeze` | local, `.freezesRequest` | runs only when the `PUT` can go out at once (custody mirror writable, key shares settled); commits the exact bytes and, for ciphertext, the custody watermark (C34) |
/// | `transmit` | remote | waits for `CustodyMirror.ensure(atLeast:)`, then `PUT /send/{type}/{txnId}` with the committed bytes; its recording is DC's `record` step. `400 M_DUPLICATE_ANNOTATION` on an annotation means the user already reacted with that key: the item settles as done and leaves the lane |
///
/// The two readiness-gated local steps are declared `.freezesRequest` so the engine runs the kind's readiness
/// wait before them (backbone 4.4: a readiness wait writes nothing and parks nothing); they freeze nothing, and
/// `editability` keeps every step before `transmit` editable in place: an item is frozen exactly when `encrypt`
/// or `freeze` committed (DC 12.7, attack R2-INTEGRITY-09).
///
/// ```swift
/// try kinds.register(SendRoomEventKind(context: context))
/// ```
package struct SendRoomEventKind: IntentKind {
    /// `sync.sendRoomEvent`.
    package static let id = IntentKindID("sync.sendRoomEvent")
    /// The user sees it; a server that keeps failing is given up on within the spec's five minutes, and the item turns
    /// `failed(.noAnswer)` ("Not delivered" with Try Again, `instant_messaging.md` 143 to 147). The profile is not
    /// persisted, so no payload version changes with it.
    package static let profile = RetryProfile.roomSend
    /// The first step.
    package static let initialStep = SendRoomEventStep.prepare
    /// A trust-policy block parks in order (C69); so does a send on a room's lane held for want of a connection.
    package static let userParking = UserParking.mayPark
    /// What the person sends into a room (messages, reactions, edits) is held after an hour without a connection; call
    /// and verification events keep their own lifetimes and are never held.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        switch lane {
        case .room: ConnectivityBounds.personsAct
        default: nil
        }
    }
    /// Room, call and verification lanes.
    package static let permittedLanes: Set<LaneKind> = [.room, .call, .verification]
    /// Version 2 adds the verification lane (`SendLane.verification`); version 1 payloads read unchanged, and a
    /// build that knows only version 1 neither runs nor writes a version 2 payload (backbone 4.2), so it never
    /// sends a verification event without handing its request's event ID to EI. Version 3 adds the upload state
    /// `direct` (`POST /upload` for a server that does not recognise `create`, CR-W7-13), which a version 2 build
    /// could not decode. Version 4 adds a reserved media ID's `unused_expires_at` (`"expires"`) and a part's renewal
    /// after an expired ID (`"renewal"`, R181): a version 3 payload reads with no expiry and its IDs original, and a
    /// version 3 build never runs a version 4 payload, whose replaced ID it would not bound. Version 5 adds a send's
    /// confinement to unencrypted rooms (`"only"`, `SendConfinement`): a version 4 payload reads as going into any room,
    /// and a version 4 build never runs a version 5 payload, which it would send into an encrypted room. The optional
    /// inbox sequence and frozen emoji list are compatible with older version 5 payloads and readers: neither affects
    /// the request.
    package static let payloadVersions = DeclaredPayloadVersions(oldestReadable: 1, current: 5)

    /// The steps' dependencies.
    let context: SendContext
    /// Creates the staged-media holds of a sent message; its registry holds `StagedMediaKind`.
    let creator: IntentCreator
    /// Records the emoji a sent event used (`EmojiUseRecording`).
    let emoji: EmojiUseRecording

    /// A kind over `context`, creating holds through `creator` and recording a sent event's emoji through `emoji`.
    package init(context: SendContext, creator: IntentCreator, emoji: EmojiUseRecording = .none) {
        self.context = context
        self.creator = creator
        self.emoji = emoji
    }

    /// Placement of each step (see the table above).
    package func placement(of step: SendRoomEventStep) -> StepPlacement {
        switch step {
        case .prepare, .checkLimits: .local(.ordinary)
        case .awaitPrerequisites, .prepareShares, .encrypt, .freeze: .local(.freezesRequest)
        case .fetchEncryptionState, .fetchMembers, .createMedia, .uploadThumbnail, .uploadFile, .transmit: .remote(.idempotent, .response)
        }
    }

    /// The room's lane, the call's or the room's verification lane.
    package func lane(for payload: SendRoomEventPayload) -> Lane {
        payload.lane.lane(in: payload.room)
    }

    /// Runs a local step.
    package func runLocal(_ step: SendRoomEventStep, _ payload: SendRoomEventPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SendRoomEventStep, SendRoomEventPayload>
    {
        let steps = SendSteps(context: context, emoji: emoji)
        switch step {
        case .prepare: return try steps.prepare(payload, in: &txn)
        case .awaitPrerequisites: return try steps.prerequisites(payload, in: &txn)
        case .checkLimits: return try steps.checkLimits(payload, in: &txn)
        case .prepareShares: return try steps.prepareShares(payload, in: &txn)
        case .encrypt: return try steps.encrypt(payload, in: &txn)
        case .freeze: return try steps.freeze(payload, in: &txn)
        case .fetchEncryptionState, .fetchMembers, .createMedia, .uploadThumbnail, .uploadFile, .transmit: return .failed(.localFault)
        }
    }

    /// Performs a remote step from the committed payload.
    package func runRemote(_ step: SendRoomEventStep, _ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure)
        -> SendResponse
    {
        try await SendRequests(context: context).perform(step, payload, trace: trace)
    }

    /// Records a remote step's response.
    package func record(
        _ step: SendRoomEventStep, _ response: SendResponse, _ payload: SendRoomEventPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<SendRoomEventStep, SendRoomEventPayload> {
        try SendRecording(context: context, creator: creator, emoji: emoji).record(step, response, payload, in: &txn)
    }

    /// A definitive rejection is a failure: the item stays in the queue with the server's reason (C54).
    package func interpret(_ rejection: ErrorCode, at step: SendRoomEventStep) -> RejectionMeaning {
        .failure
    }

    /// A room or call item waits for the user's retry or cancel (C54) with its failed phase written in this transaction
    /// from `reason` (a rejection's code, a give-up's `noAnswer`, a local fault), so the row, the room summary's
    /// `send_queue` and the "not sent" list say it failed; a phase a local step already wrote (`blocked`, or `failed`
    /// with its own reason such as `notJoined`) is kept. A verification item has neither an echo nor a preview to offer
    /// the user, so its failure goes to the flow's owner, EI, and leaves the lane (`VerificationLaneFailures`, CR-W7-9).
    /// Either way the send's share watch ends (`ShareWaitWatches`, CR-W13-138): a failed send waits for no share. A
    /// confined send withheld from an encrypted room (`SendConfinement`, ended `preconditionFailed` with its row already
    /// gone) has nothing for the user to retry: it leaves the lane, and the agent's operation reads how it ended.
    package func failing(_ payload: SendRoomEventPayload, because reason: TerminalReason, in txn: inout WriteTransaction)
        throws(StoreFailure) -> FailureHandling
    {
        context.shareWatches.release(for: payload.transaction)
        if case .preconditionFailed = reason, case .unencryptedRooms = payload.confinement {
            return .handledByOwner(discarding: [])
        }
        switch payload.lane {
        case .room, .call:
            if case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) {
                switch record.phase {
                case .blocked, .failed, .withdrawn: break
                case .queued, .waiting, .uploading, .sending, .sent: try OutgoingRows.setPhase(.failed(.of(reason)), of: record, in: &txn)
                }
            }
            return .awaitsUser
        case .verification(let send):
            return try VerificationLaneFailures(verification: context.verification).handle(send, payload, because: reason, in: &txn)
        }
    }

    /// Never asked: every remote step is idempotent and confirmed by its response.
    package func verify(_ step: SendRoomEventStep, _ payload: SendRoomEventPayload, trace: TraceID) async
        -> VerificationOutcome<SendResponse>
    {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: SendRoomEventStep, _ payload: SendRoomEventPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The same bytes and transaction ID again (backbone 4.5): reads are read again, an upload goes to the same
    /// media ID, and the `PUT` is deduplicated by its transaction ID. A media ID the server let expire (its
    /// `unused_expires_at` passed on the homeserver's clock, or the upload answered `404 M_NOT_FOUND`) is not resent
    /// to: the part gets a new ID from `createMedia` once, a thumbnail is re-created rather than skipped, and a
    /// replacement that expires too fails the file (and leaves the thumbnail out) unless the user's Try Again came since
    /// (R181).
    package func resumption(of step: SendRoomEventStep) -> Resumption<SendRoomEventStep> {
        .resendCommittedBytes
    }

    /// Waits until the step can make progress (backbone 4.4 readiness waits).
    package func awaitReadiness(for step: SendRoomEventStep, _ payload: SendRoomEventPayload) async {
        await SendReadiness(context: context).await(step, payload)
    }

    /// Frozen exactly from `transmit` on: every earlier step, remote reads and uploads included, carries no
    /// bytes of the event, so an edit rewrites the content and a cancel deletes the item (DC 12.7).
    package func editability(at step: SendRoomEventStep) -> Editability {
        switch step {
        case .transmit: .bytesFrozen
        case .prepare, .awaitPrerequisites, .fetchEncryptionState, .fetchMembers, .checkLimits, .createMedia, .uploadThumbnail, .uploadFile,
            .prepareShares, .encrypt, .freeze:
            .inPlace
        }
    }
}

/// The steps of `sync.sendRoomEvent` (DC 12.4, 12.5).
package enum SendRoomEventStep: String, IntentStep, CaseIterable {
    /// Size check and target resolution.
    case prepare
    /// Own join, encryption state, members and the custody mirror.
    case awaitPrerequisites
    /// `GET /rooms/{roomId}/state/m.room.encryption/`.
    case fetchEncryptionState
    /// `GET /rooms/{roomId}/members?at=`.
    case fetchMembers
    /// The server's upload limit.
    case checkLimits
    /// Reserve media IDs for the missing parts of this attachment.
    case createMedia
    /// `PUT /upload/{server}/{mediaId}` of the thumbnail.
    case uploadThumbnail
    /// `PUT /upload/{server}/{mediaId}` of the file.
    case uploadFile
    /// EI's `prepareShares`.
    case prepareShares
    /// Megolm encryption of the committed plaintext (freezes).
    case encrypt
    /// The plaintext request bytes of a room confirmed unencrypted (freezes).
    case freeze
    /// `PUT /rooms/{roomId}/send/{eventType}/{txnId}`.
    case transmit
}

/// What a remote step of a send returned.
package enum SendResponse: Sendable {
    /// The state endpoint's answer for `m.room.encryption`.
    case encryptionState(EncryptionStateAnswer)
    /// The room's member events.
    case members([ReceivedEvent])
    /// A media ID reserved for the next file, with its expiry.
    case created(ReservedMedia)
    /// Both pending parts got independent IDs. The next step still uploads the thumbnail first.
    case reservedPair(thumbnail: ReservedMedia, original: ReservedMedia)
    /// The server does not recognise `create`: every file still without a media ID goes up with `POST /upload`.
    case createUnrecognized
    /// The file or thumbnail now lives at this URI.
    case uploaded(MxcUri)
    /// The thumbnail upload was refused; the message goes out without it (C91).
    case thumbnailSkipped
    /// The part's reserved media ID expired (`unused_expires_at` passed, or `404 M_NOT_FOUND` on its `PUT`): the
    /// recording reserves a new one once (R181).
    case mediaExpired
    /// The server, or a proxy in front of it, refused the file as too large (`413`): the item is blocked, never retried.
    case fileTooLarge
    /// The server's event ID for the `PUT`.
    case sent(EventId)
    /// The server refused an annotation with `400 M_DUPLICATE_ANNOTATION` (`event_annotations.md`, "Avoiding duplicate
    /// annotations"): the user's annotation with this key already exists, so the reaction is done.
    case duplicateAnnotation
    /// The server refused a media ID, the file's upload or the `PUT` for a limit, kept as the item's failure (CR-W6-16).
    case refused(SendFailure)
    /// Nothing was sent: the bytes were in clear and the room is encrypted or expected encrypted (`ClearSendGuard`).
    case clearRefused
}
