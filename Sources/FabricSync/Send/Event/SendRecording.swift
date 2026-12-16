internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricStore
internal import FabricWork
internal import os

/// The recording transactions of `sync.sendRoomEvent`'s remote steps (DC 12.4, 12.5); `transmit`'s is DC's
/// `record` step: the row turns `sent(eventId)`, the transaction ID is linked to the event, items relating to
/// this one point at the event, and the intent succeeds.
struct SendRecording {
    /// The dependencies.
    let context: SendContext
    /// Creates the staged-media holds; its registry holds `StagedMediaKind`.
    let creator: IntentCreator
    /// Records the emoji the sent event used.
    let emoji: EmojiUseRecording

    /// The result type of every recording.
    typealias Result = StepResult<SendRoomEventStep, SendRoomEventPayload>

    /// Records `response` of `step`.
    func record(_ step: SendRoomEventStep, _ response: SendResponse, _ payload: SendRoomEventPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> Result
    {
        switch (step, response) {
        case (.fetchEncryptionState, .encryptionState(let answer)):
            guard case .fetchingEncryption(let issued) = payload.stage else {
                return .failed(.localFault)
            }
            _ = try RoomStateIngest(account: context.account).applyEncryptionStateAnswer(answer, room: payload.room, issuedAt: issued, in: &txn)
            if case .encryption = try ExpectedEncryption.pending(payload.room, in: txn) {
                // A room expected encrypted that the answer did not settle (a 404 while the server is still creating it,
                // or a server that dropped the event): the send asked once and now waits for sync (`SendGate`).
                return .next(.awaitPrerequisites, payload.at(.waiting(since: try PendingCommit.read(in: txn))))
            }
            return .next(.awaitPrerequisites, payload.at(.fresh))
        case (.fetchMembers, .members(let events)):
            guard case .fetchingMembers(let fetch) = payload.stage else {
                return .failed(.localFault)
            }
            try MemberListApply.apply(events, room: payload.room, fetch: fetch, in: &txn)
            return .next(.awaitPrerequisites, payload.at(.fresh))
        case (.createMedia, .reservedPair(let preview, let original)):
            guard case .files(let parts) = payload.media, case .file(let thumbnail) = parts.thumbnail,
                case .pending = thumbnail.state, case .pending = parts.file.state
            else {
                return .failed(.localFault)
            }
            return try uploads(payload, in: &txn) { uploads in
                uploads.withThumbnail(.file(thumbnail.with(.created(preview)))).withFile(.created(original))
            }
        case (.createMedia, .created(let reserved)):
            return try uploads(payload, in: &txn) { uploads in
                if case .file(let thumbnail) = uploads.thumbnail, case .pending = thumbnail.state {
                    return uploads.withThumbnail(.file(thumbnail.with(.created(reserved))))
                }
                return uploads.withFile(.created(reserved))
            }
        case (.createMedia, .createUnrecognized):
            return try uploads(payload, in: &txn) { $0.direct() }
        case (.uploadThumbnail, .uploaded(let uri)):
            return try uploads(payload, in: &txn) { uploads in
                guard case .file(let thumbnail) = uploads.thumbnail else {
                    return uploads
                }
                return uploads.withThumbnail(.file(thumbnail.with(.uploaded(uri))))
            }
        case (.uploadThumbnail, .thumbnailSkipped):
            return try uploads(payload, in: &txn) { uploads in
                guard case .file(let thumbnail) = uploads.thumbnail else {
                    return uploads
                }
                return uploads.withThumbnail(.skipped(thumbnail))
            }
        case (.uploadFile, .uploaded(let uri)):
            return try uploads(payload, in: &txn) { $0.withFile(.uploaded(uri)) }
        case (.uploadThumbnail, .mediaExpired):
            return try thumbnailExpired(payload, in: &txn)
        case (.uploadFile, .mediaExpired):
            return try fileExpired(payload, in: &txn)
        case (.uploadFile, .fileTooLarge):
            return try fileTooLarge(payload, in: &txn)
        case (.transmit, .sent(let event)):
            try sent(event, payload, in: &txn)
            return .succeeded
        case (.transmit, .duplicateAnnotation):
            try alreadyReacted(payload, in: &txn)
            return .succeeded
        case (.createMedia, .refused(let failure)), (.uploadFile, .refused(let failure)), (.transmit, .refused(let failure)):
            return try refused(failure, payload, in: &txn)
        case (.uploadThumbnail, .clearRefused), (.uploadFile, .clearRefused), (.transmit, .clearRefused):
            return try clearRefused(payload, in: &txn)
        default:
            return .failed(.localFault)
        }
    }

    /// The last check refused the item's bytes in clear (`ClearSendGuard`); they never left. When the room's state
    /// changed after the bytes were planned, or the store could not be read then, the item is planned again from its
    /// prerequisites, which find the room encrypted or wait for it, and restart any upload in ciphertext. When the store
    /// says the room is encrypted or expected encrypted and the send's decision still says clear, the two disagree, and planning again would make the same bytes for the same refusal without end
    /// (the lead's decision of 2026-11-16): the refusal is final for this attempt, the item ends not sent as
    /// `couldNotEncrypt`, and only the person's Try Again plans it again.
    private func clearRefused(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard try ClearSendGuard.storeRefuses(payload.room, in: txn), case .ready(.plaintext) = try SendGate(context: context).evaluate(payload, in: txn)
        else {
            return .next(.awaitPrerequisites, payload.at(.fresh))
        }
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        Log.sync.fault("a send's decision said clear for a room its last check refused clear bytes for; the attempt ends not sent")
        try OutgoingRows.setPhase(.failed(.couldNotEncrypt), of: record, in: &txn)
        return .failed(.localFault)
    }

    /// The server refused the item for a limit: the row keeps the failure with the limit's payload (DC 12.3 `failed`,
    /// CR-W6-16) and the intent fails with the error's code, waiting for the user's Try Again or Delete (C54).
    private func refused(_ failure: SendFailure, _ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        let code: String
        switch failure {
        case .userLimited: code = SendFailure.userLimitCode
        case .resourceLimited: code = SendFailure.resourceLimitCode
        case .rejected, .noAnswer, .serverNotAnswering, .identityUnconfirmed, .encryptionUnsupported, .notJoined, .attachmentUnreadable, .targetGone,
            .keptUnencrypted, .couldNotEncrypt,
            .localFault:
            return .failed(.localFault)
        }
        try OutgoingRows.setPhase(.failed(failure), of: record, in: &txn)
        return .failed(SendCodes.terminal(code))
    }

    /// The file was refused as too large after its upload started: the item is blocked like one the server's stated
    /// limit stopped before any byte moved (C91), so it offers no Try Again. The stated limit is named only when the file
    /// is larger than it: a file within it was refused by something stricter the app cannot know (a proxy's limit), and
    /// naming the server's figure would be wrong.
    private func fileTooLarge(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn), case .files(let uploads) = payload.media else {
            return .failed(.localFault)
        }
        let named: Int64 =
            switch try context.uploadLimit.uploadLimit(in: txn) {
            case .bytes(let limit) where uploads.file.staged.size > limit: limit
            case .bytes, .unknown: 0
            }
        try OutgoingRows.setPhase(.blocked(.fileTooLarge(limit: named)), of: record, in: &txn)
        return .failed(SendCodes.terminal(SendCodes.tooLarge))
    }

    /// The thumbnail's media ID expired (R181): it gets a new one rather than being skipped, unless its replacement
    /// expired too without the user's Try Again since, when the message goes out without it, as after a refusal (C91).
    private func thumbnailExpired(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .files(let current) = payload.media, case .file(let thumbnail) = current.thumbnail else {
            return .failed(.localFault)
        }
        let retried = try retriedSinceFailure(payload, in: txn)
        return try uploads(payload, in: &txn) { uploads in
            switch thumbnail.afterExpiry(retried: retried) {
            case .replace(let renewed): uploads.withThumbnail(.file(renewed))
            case .exhausted: uploads.withThumbnail(.skipped(thumbnail))
            }
        }
    }

    /// The file's media ID expired (R181): it gets a new one from `createMedia`, unless its replacement expired too
    /// without the user's Try Again since, when the item fails with `M_NOT_FOUND` and waits for the user (C54), so a
    /// server that lets every ID expire never makes the send loop.
    private func fileExpired(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .files(let current) = payload.media else {
            return .failed(.localFault)
        }
        switch current.file.afterExpiry(retried: try retriedSinceFailure(payload, in: txn)) {
        case .replace(let renewed):
            return try uploads(payload, in: &txn) { $0.withFile(renewed) }
        case .exhausted:
            return .failed(SendCodes.terminal(SendCodes.notFound))
        }
    }

    /// Whether the user's Try Again reopened the item since its last failure: `retry` shows the row `queued`, and every
    /// media step's recording shows it `uploading`, so a row still `queued` at an upload's answer was retried and has not
    /// recorded a step since (DC 12.7).
    private func retriedSinceFailure(_ payload: SendRoomEventPayload, in txn: borrowing WriteTransaction) throws(StoreFailure) -> Bool {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return false
        }
        return record.phase == .queued
    }

    /// Applies `change` to the uploads and moves to the next media step, or to the freezing path once every file
    /// is up; the row shows the bytes done.
    private func uploads(
        _ payload: SendRoomEventPayload, in txn: inout WriteTransaction, _ change: (MediaUploads) -> MediaUploads
    ) throws(StoreFailure) -> Result {
        guard case .files(let current) = payload.media, case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        let uploads = change(current)
        let next = payload.with(.files(uploads))
        try OutgoingRows.setPhase(.uploading(done: uploads.uploadedBytes, total: uploads.totalBytes), of: record, in: &txn)
        if let step = uploads.nextStep {
            return .next(step, next)
        }
        return .next(.awaitPrerequisites, next.at(.fresh))
    }

    /// The reaction the server called a duplicate (`M_DUPLICATE_ANNOTATION`): the user's annotation with that key exists,
    /// so the item ends as a cancelled reaction does (DC 12.7): its row, and with it its provisional contribution to the
    /// target's aggregate, goes in this transaction, the intent succeeds, and the room's lane moves on. No `event_txn` link
    /// is written, so an item still waiting for this one (a redaction of the reaction) finds its target gone and ends
    /// without a request, as after a cancel.
    private func alreadyReacted(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return
        }
        try OutgoingRows.delete(record, in: &txn)
    }

    /// The `record` step: `sent(eventId)`, the `event_txn` link, dependents pointed at the event, the staged media
    /// handed to the media repository's import window, this device's in-room verification request handed to EI as
    /// its flow's ID (EI 1.24), the emoji the event used counted (`EmojiUseRecording`), and reconciliation at once when
    /// sync already stored the event (DC 12.6).
    private func sent(_ event: EventId, _ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) {
        try OutgoingRows.resolvePendingTargets(of: payload.transaction, to: event, room: payload.room, in: &txn)
        let nid = try txn.intern(payload.room)
        let eventNid = try txn.intern(event, receivedIn: nid).nid
        try txn.execute(OutgoingSQL.linkTransaction, Parameters(payload.transaction.rawValue, eventNid, [UInt8]?.none), effect: .bookkeeping)
        if case .verification(.request(let user)) = payload.lane {
            try context.verification.recordInRoomRequest(event, room: payload.room, to: user, in: &txn)
        }
        if case .files(let uploads) = payload.media {
            try StagedMediaKind.hold(uploads, transaction: payload.transaction, creator: creator, in: &txn)
        }
        let row: OutgoingRecord?
        switch try OutgoingRows.record(of: payload.transaction, in: txn) {
        case .found(let record): row = record
        case .noRow: row = nil
        }
        try emoji.record(payload, outgoing: row, facts: context.facts, in: &txn)
        guard let record = row else {
            return
        }
        if try OutgoingReconciliation.isStored(eventNid, in: txn) {
            try OutgoingRows.delete(record, in: &txn)
            return
        }
        try OutgoingRows.setPhase(.sent(event), of: record, in: &txn)
    }
}
