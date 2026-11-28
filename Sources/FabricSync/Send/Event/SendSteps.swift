internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricStore
internal import FabricWork
internal import Foundation
internal import os

/// The local steps of `sync.sendRoomEvent` (DC 12.4, 12.5), each one fenced transaction that reads the item's
/// `outgoing` row and writes its phase with the step's result.
struct SendSteps {
    /// The dependencies.
    let context: SendContext
    /// Captures the emoji that the response will count.
    let emoji: EmojiUseRecording

    /// The result type of every step.
    typealias Result = StepResult<SendRoomEventStep, SendRoomEventPayload>

    /// `prepare`: the size check (content plus envelope under 65,536 bytes) and a pending target's event.
    func prepare(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        let size = SendSize.of(try OutgoingRows.content(of: record, in: txn), type: payload.eventType, room: payload.room, sender: context.account)
        guard size < SendSize.limit else {
            try OutgoingRows.setPhase(.blocked(.contentTooLarge(bytes: size)), of: record, in: &txn)
            return .failed(SendCodes.terminal(SendCodes.tooLarge))
        }
        guard case .pending(let target) = payload.target else {
            return .next(.awaitPrerequisites, payload.at(.fresh))
        }
        switch try TargetResolution.resolve(target, in: txn) {
        case .event(let event):
            try OutgoingRows.resolvePendingTargets(of: target, to: event, room: payload.room, in: &txn)
            return .next(.awaitPrerequisites, payload.targeting(.event(event)).at(.fresh))
        case .notSentYet:
            return .failed(.localFault)
        case .gone:
            try OutgoingRows.setPhase(.failed(.targetGone), of: record, in: &txn)
            return .failed(SendCodes.terminal(SendCodes.notFound))
        }
    }

    /// `awaitPrerequisites`: the gate's verdict decides the next step; an unmet prerequisite that resolves
    /// without a request writes the waiting phase once and waits for a later commit (`SendReadiness`). A room expected
    /// encrypted whose creation sync has not shown in full waits the same way, as long as an encrypted send waits for the
    /// server (`EncryptionService.serverWaitBound`, time online), then fails as not sent because the server did not
    /// answer; it is never sent in clear instead. A send confined to
    /// unencrypted rooms (`SendConfinement`) whose room is known encrypted ends here, before any request, its outgoing
    /// row deleted, as `preconditionFailed`; `freeze` sends a room that turned encrypted after this step back here.
    func prerequisites(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        switch try SendGate(context: context).evaluate(payload, in: txn) {
        case .ready(let form):
            if case .files(let uploads) = payload.media, uploads.mode != form.uploadMode || !uploads.complete {
                let restarted = uploads.mode == form.uploadMode ? uploads : uploads.restarted(for: form.uploadMode)
                return .next(.checkLimits, payload.with(.files(restarted)).at(.fresh))
            }
            return .next(form.freezingStep, payload.at(.fresh))
        case .wait(let prerequisite):
            try showPhase(.waiting(prerequisite), of: record, in: &txn)
            return .next(.awaitPrerequisites, payload.at(.waiting(since: try PendingCommit.read(in: txn))))
        case .awaitCreation(let pending):
            guard context.encryption.serverWait(of: record.intent) < context.encryption.serverWaitBound else {
                Log.sync.notice("a send into a room expected encrypted gave up: the room's encryption or invitations never arrived")
                try OutgoingRows.setPhase(.failed(.serverNotAnswering), of: record, in: &txn)
                return .failed(.gaveUp)
            }
            try showPhase(.waiting(pending == .encryption ? .encryptionKnown : .completeMembership), of: record, in: &txn)
            return .next(.awaitPrerequisites, payload.at(.waiting(since: try PendingCommit.read(in: txn))))
        case .fetchEncryption:
            try showPhase(.waiting(.encryptionKnown), of: record, in: &txn)
            return .next(.fetchEncryptionState, payload.at(.fetchingEncryption(issuedAt: try PendingCommit.read(in: txn))))
        case .fetchMembers:
            try showPhase(.waiting(.completeMembership), of: record, in: &txn)
            let nid = try txn.intern(payload.room)
            guard let capture = try MemberCapture.read(nid, in: txn) else {
                return .next(.awaitPrerequisites, payload.at(.waiting(since: try PendingCommit.read(in: txn))))
            }
            let fetch = MemberFetch(at: try Self.streamToken(in: txn), issuedAt: try PendingCommit.read(in: txn), capture: capture)
            return .next(.fetchMembers, payload.at(.fetchingMembers(fetch)))
        case .notJoined:
            try OutgoingRows.setPhase(.failed(.notJoined), of: record, in: &txn)
            return .failed(SendCodes.terminal(SendCodes.forbidden))
        case .refuse(let algorithm):
            try OutgoingRows.setPhase(.failed(.encryptionUnsupported(algorithm: algorithm)), of: record, in: &txn)
            return .failed(SendCodes.terminal(SendCodes.unsupportedAlgorithm))
        case .withhold:
            try OutgoingRows.delete(record, in: &txn)
            return .failed(.preconditionFailed)
        }
    }

    /// `checkLimits`: compares the files with the server's `m.upload.size` before any byte moves (C91), and checks
    /// that the staged files exist.
    func checkLimits(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn), case .files(let uploads) = payload.media
        else {
            return .failed(.localFault)
        }
        if case .bytes(let limit) = try context.uploadLimit.uploadLimit(in: txn), uploads.file.staged.size > limit {
            try OutgoingRows.setPhase(.blocked(.fileTooLarge(limit: limit)), of: record, in: &txn)
            return .failed(SendCodes.terminal(SendCodes.tooLarge))
        }
        let staged = [uploads.file.staged] + Self.thumbnailFile(uploads.thumbnail)
        guard staged.allSatisfy({ FileManager.default.fileExists(atPath: $0.url(in: context.staging).path(percentEncoded: false)) }) else {
            try OutgoingRows.setPhase(.failed(.attachmentUnreadable), of: record, in: &txn)
            return .failed(.localFault)
        }
        try OutgoingRows.setPhase(.uploading(done: uploads.uploadedBytes, total: uploads.totalBytes), of: record, in: &txn)
        return .next(uploads.nextStep ?? Self.form(of: uploads.mode).freezingStep, payload)
    }

    /// `prepareShares`: EI prepares the room's session and the key shares the event waits for (EI 1.17), for the
    /// purpose of the send's lane: a verification event's keys go to both users' devices and never wait on the
    /// sharing policy (EI 1.18).
    func prepareShares(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        switch try context.encryption.prepareShares(room: payload.room, purpose: payload.lane.purpose, send: record.intent, in: &txn) {
        case .ready(let session, let dependencies, _):
            return .next(.encrypt, payload.at(.prepared(PreparedShares(session: session, dependencies: dependencies))))
        case .waiting(let wait, let recheck):
            try showPhase(.waiting(Self.prerequisite(of: wait)), of: record, in: &txn)
            let since = try PendingCommit.read(in: txn)
            try context.shareWatches.open(for: payload.transaction, intent: record.intent, since: since, on: context.feed, in: txn)
            return .next(.prepareShares, payload.at(.sharing(since: since, recheck: recheck)))
        case .blocked:
            try OutgoingRows.setPhase(.blocked(.trustPolicy), of: record, in: &txn)
            return .park(.blockedByPolicy)
        case .notEncrypted:
            return .next(.awaitPrerequisites, payload.at(.fresh))
        case .failed(let failure):
            try OutgoingRows.setPhase(.failed(Self.failure(of: failure)), of: record, in: &txn)
            return .failed(.gaveUp)
        }
    }

    /// The failure a share failure shows.
    private static func failure(of failure: ShareFailure) -> SendFailure {
        switch failure {
        case .serverNotAnswering: .serverNotAnswering
        case .identityUnconfirmed: .identityUnconfirmed
        }
    }

    /// `encrypt` (freezing): encrypts the committed plaintext with exactly the prepared session once its key shares
    /// settled and the custody mirror is writable, and commits the ciphertext with the transaction's custody
    /// watermark (DC 12.2, 12.4; C34).
    func encrypt(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        guard case .prepared(let shares) = payload.stage else {
            return .next(.prepareShares, payload.at(.fresh))
        }
        guard case .encrypt = EncryptionDecision.of(try context.facts.encryption(of: payload.room, in: txn), eventType: payload.eventType) else {
            return .next(.awaitPrerequisites, payload.at(.fresh))
        }
        if case .files(let uploads) = payload.media, uploads.mode != .ciphertext {
            return .next(.checkLimits, payload.with(.files(uploads.restarted(for: .ciphertext))).at(.fresh))
        }
        guard case .writable = context.custody.availability() else {
            try showPhase(.waiting(.custodyMirrorWritable), of: record, in: &txn)
            return .next(.encrypt, payload)
        }
        let progress = try ShareSettlement.of(shares.dependencies, in: txn)
        let waited = progress == .pending ? context.encryption.settlementWait(of: record.intent) : .zero
        switch ShareSettlement.step(progress, waited: waited, bound: context.encryption.serverWaitBound) {
        case .proceed:
            context.encryption.endSettlementWait(of: record.intent)
        case .wait:
            try showPhase(.waiting(.keyShares), of: record, in: &txn)
            return .next(.encrypt, payload)
        case .prepareAgain:
            return .next(.prepareShares, payload.at(.fresh))
        case .giveUp:
            Log.sync.notice("an encrypted send gave up: its key shares did not settle within the server bound")
            context.encryption.endSettlementWait(of: record.intent)
            try OutgoingRows.setPhase(.failed(.serverNotAnswering), of: record, in: &txn)
            return .failed(.gaveUp)
        }
        let plaintext = OutgoingContent(eventType: payload.eventType, content: try Self.frozenContent(of: record, payload, in: txn))
        let encrypted: EncryptedContent
        do {
            encrypted = try context.encryption.encrypt(
                room: payload.room, purpose: payload.lane.purpose, content: plaintext, prepared: shares.session, in: &txn)
        } catch {
            switch error {
            case .sessionReplaced: return .next(.prepareShares, payload.at(.fresh))
            case .store(let failure): throw failure
            }
        }
        guard case .object(let ciphertext) = encrypted.content else {
            return .failed(.localFault)
        }
        try OutgoingRows.setPhase(.sending, of: record, in: &txn)
        let frozen = FrozenEvent(
            wireType: encrypted.eventType, content: ciphertext, custody: .watermark(encrypted.watermark),
            emoji: emoji.capture(record, for: payload, content: plaintext.content))
        return .next(.transmit, payload.at(.frozen(frozen)))
    }

    /// `freeze` (freezing): commits the plaintext request bytes of a room confirmed unencrypted (C34); a room that
    /// turned encrypted, or whose state became unknown, goes back to its prerequisites.
    func freeze(_ payload: SendRoomEventPayload, in txn: inout WriteTransaction) throws(StoreFailure) -> Result {
        guard case .found(let record) = try OutgoingRows.record(of: payload.transaction, in: txn) else {
            return .failed(.localFault)
        }
        let content = try Self.frozenContent(of: record, payload, in: txn)
        switch EncryptionDecision.of(try context.facts.encryption(of: payload.room, in: txn), eventType: payload.eventType, content: content) {
        case .plaintext, .serverReadable:
            break
        case .encrypt, .awaitState, .refuse:
            return .next(.awaitPrerequisites, payload.at(.fresh))
        }
        if case .files(let uploads) = payload.media, uploads.mode != .plaintext {
            return .next(.awaitPrerequisites, payload.at(.fresh))
        }
        try OutgoingRows.setPhase(.sending, of: record, in: &txn)
        let frozen = FrozenEvent(
            wireType: payload.eventType, content: content, custody: .none,
            emoji: emoji.capture(record, for: payload, content: content))
        return .next(.transmit, payload.at(.frozen(frozen)))
    }

    /// Writes `phase` unless the row already shows it, so a step that waits again commits no visible change.
    private func showPhase(_ phase: OutgoingPhase, of record: OutgoingRecord, in txn: inout WriteTransaction) throws(StoreFailure) {
        guard record.phase != phase else {
            return
        }
        try OutgoingRows.setPhase(phase, of: record, in: &txn)
    }

    /// The content the freezing step commits: the row's content with its relation pointed at the resolved target
    /// and a media message's uploads added.
    private static func frozenContent(of record: OutgoingRecord, _ payload: SendRoomEventPayload, in txn: borrowing WriteTransaction)
        throws(StoreFailure) -> JSONObject
    {
        let content = RelationFill.apply(try OutgoingRows.content(of: record, in: txn), target: payload.target)
        return try MediaContent.complete(content, with: payload.media)
    }

    /// The stored stream position, the `at` of a member fetch.
    private static func streamToken(in txn: borrowing WriteTransaction) throws(StoreFailure) -> SyncToken? {
        switch try txn.streamPosition() {
        case .stored(let record):
            switch record.phase {
            case .streaming(let token): token
            case .awaitingSkeleton: nil
            }
        case .notStarted:
            nil
        }
    }

    /// The prerequisite a share wait shows.
    private static func prerequisite(of wait: ShareWait) -> Prerequisite {
        switch wait {
        case .ownMembershipPending: .ownJoinObserved
        case .membersIncomplete: .completeMembership
        case .gateUnconfirmed: .identityCheck
        case .homeserverTimeUnknown: .serverAnswer
        case .deviceListsQuerying, .olmSessionsClaiming: .keyShares
        }
    }

    /// The form a decided upload mode belongs to.
    private static func form(of mode: UploadMode) -> SendForm {
        switch mode {
        case .ciphertext: .encrypted
        case .plaintext, .undecided: .plaintext
        }
    }

    /// The staged thumbnail that still goes up, if any.
    private static func thumbnailFile(_ thumbnail: ThumbnailUpload) -> [StagedUpload] {
        switch thumbnail {
        case .file(let upload): [upload.staged]
        case .none, .skipped: []
        }
    }
}
