internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import Foundation

/// The remote steps of `sync.sendRoomEvent` (DC 12.4, 12.5) issue requests from the committed payload outside any
/// transaction. Only the two empty media ID reservations for one attachment can run together.
///
/// `transmit` first waits for the custody mirror to hold the watermark committed with the ciphertext (EI 1.7;
/// normally already written by the post-commit hook), then sends the frozen bytes under the item's transaction
/// ID; a retry, a restart or another owner resends the same bytes and ID (backbone 4.5, C34). The crash points
/// around the `PUT` stand for a process killed after the freezing commit and after the server accepted it
/// (DC 20.3), each ending this owner's run as a lost lease would.
///
/// A media ID, a file upload or the `PUT` the server refuses with a limit whose payload the user must see
/// (`M_USER_LIMIT_EXCEEDED`, `M_RESOURCE_LIMIT_EXCEEDED`) answers `refused` with that payload instead of throwing, so its
/// recording keeps it on the row as the item's failure (DC 12.3; CR-W6-16): a thrown failure carries only the code.
struct SendRequests {
    /// The dependencies.
    let context: SendContext

    /// Performs `step`.
    func perform(_ step: SendRoomEventStep, _ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        switch step {
        case .fetchEncryptionState: return try await encryptionState(payload, trace: trace)
        case .fetchMembers: return try await members(payload, trace: trace)
        case .createMedia: return try await createMedia(payload, trace: trace)
        case .uploadThumbnail: return try await uploadThumbnail(payload, trace: trace)
        case .uploadFile: return try await uploadFile(payload, trace: trace)
        case .transmit: return try await transmit(payload, trace: trace)
        case .prepare, .awaitPrerequisites, .checkLimits, .prepareShares, .encrypt, .freeze: throw .classified(.localFault)
        }
    }

    /// `GET /rooms/{roomId}/state/m.room.encryption/?format=event`: 404 confirms the room unencrypted (C86). An answer
    /// that is not the room's `m.room.encryption` state event (a server that ignores `format=event` and sends the content
    /// alone, or any other event) proves nothing about the room's encryption, so it is the server's protocol violation and
    /// is retried under the kind's policy: recorded, it would leave the encryption unknown and the send would ask again at
    /// once, without end.
    private func encryptionState(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        let type: EventType
        do {
            type = try EventType("m.room.encryption")
        } catch {
            throw .classified(.localFault)
        }
        let endpoint = GetRoomStateWithKey(roomId: payload.room, eventType: type, stateKey: StateKey(""), format: .event)
        let received: Received<JSONValue>
        do {
            received = try await context.sender.read(endpoint, scope: context.device.scope, options: Self.readOptions(trace))
        } catch .rejected(_, status: 404) {
            return .encryptionState(.notFound)
        } catch {
            throw RemoteFailure(error)
        }
        guard let document = try? JSONDocument.parse(received.value.encoded()) else {
            throw .classified(.protocolViolation)
        }
        let decoded = TimelineEvent.decode(document.root, room: .container(payload.room))
        guard case .valid(let event, _) = decoded, event.type.rawValue == "m.room.encryption", event.category == .state(StateKey("")) else {
            throw .classified(.protocolViolation)
        }
        return .encryptionState(.event(decoded))
    }

    /// `GET /rooms/{roomId}/members?at=<stored token>` (DC 9.3).
    private func members(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        guard case .fetchingMembers(let fetch) = payload.stage else {
            throw .classified(.localFault)
        }
        do {
            let received = try await context.sender.read(
                GetMembersByRoom(roomId: payload.room, at: fetch.at?.rawValue), scope: context.device.scope, options: Self.readOptions(trace))
            return .members(received.value.chunk ?? [])
        } catch {
            throw RemoteFailure(error)
        }
    }

    /// `POST /_matrix/media/v1/create`: a media ID reserved for the next file (backbone 4.5), kept with its
    /// `unused_expires_at`. A server that does not recognise `create` switches the files to direct uploads (ES 1.3.8)
    /// rather than failing the send.
    private func createMedia(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        let transfer = MediaTransfer(context: context)
        if case .files(let parts) = payload.media, case .file(let thumbnail) = parts.thumbnail,
            case .pending = thumbnail.state, case .pending = parts.file.state,
            case .known(let versions) = await context.versions.supportedVersions(),
            versions.advertises(atLeast: MatrixVersion(major: 1, minor: 7))
        {
            return try await transfer.reservePair(trace: trace)
        }
        switch try await transfer.create(trace: trace) {
        case .created(let reserved): return .created(reserved)
        case .unrecognized: return .createUnrecognized
        case .refused(let failure): return .refused(failure)
        }
    }

    /// Uploads the thumbnail; a definitive refusal sends the message without it (C91), and an expired media ID is
    /// answered `mediaExpired` before that, so the recording reserves a new one instead of dropping the thumbnail (R181).
    private func uploadThumbnail(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        guard case .files(let uploads) = payload.media, case .file(let thumbnail) = uploads.thumbnail else {
            throw .classified(.localFault)
        }
        if uploads.mode == .plaintext, await ClearSendGuard(readers: context.readers).refuses(payload.room) {
            return .clearRefused
        }
        do {
            switch try await MediaTransfer(context: context).upload(thumbnail, mode: uploads.mode, progress: progress(payload, .thumbnail), trace: trace) {
            case .uploaded(let uri): return .uploaded(uri)
            case .expired: return .mediaExpired
            case .tooLarge, .refused: return .thumbnailSkipped
            }
        } catch .rejected, .classified(.permanent) {
            return .thumbnailSkipped
        }
    }

    /// Uploads the file; an expired media ID is answered `mediaExpired` (R181), a file refused as too large
    /// `fileTooLarge`.
    private func uploadFile(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        guard case .files(let uploads) = payload.media else {
            throw .classified(.localFault)
        }
        if uploads.mode == .plaintext, await ClearSendGuard(readers: context.readers).refuses(payload.room) {
            return .clearRefused
        }
        switch try await MediaTransfer(context: context).upload(uploads.file, mode: uploads.mode, progress: progress(payload, .original), trace: trace) {
        case .uploaded(let uri): return .uploaded(uri)
        case .expired: return .mediaExpired
        case .tooLarge: return .fileTooLarge
        case .refused(let failure): return .refused(failure)
        }
    }

    /// The transfer board's ID of one part of the item's upload, the one its echo follows.
    private func progress(_ payload: SendRoomEventPayload, _ part: TransferPart) -> TransferID {
        .outgoing(payload.transaction, part: part)
    }

    /// `PUT /rooms/{roomId}/send/{eventType}/{txnId}` with the frozen bytes, after the custody wait. A server that refuses an
    /// annotation with `400 M_DUPLICATE_ANNOTATION` says the user's annotation with that key already exists
    /// (`event_annotations.md`, "Avoiding duplicate annotations"), which is what the reaction wanted, so it settles as done
    /// rather than failing at the head of the room's lane; the same code on any other event is a rejection like any other.
    private func transmit(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        guard case .frozen(let frozen) = payload.stage else {
            throw .classified(.localFault)
        }
        if case .watermark(let watermark) = frozen.custody {
            guard case .mirrored = await context.custody.awaitMirrored(watermark) else {
                throw .classified(.ownershipLost)
            }
        }
        if case .fail = SendCrashPoints.afterFreezeBeforePut.reach() {
            throw .classified(.ownershipLost)
        }
        if ClearSendGuard.isClear(frozen.wireType, content: frozen.content), await ClearSendGuard(readers: context.readers).refuses(payload.room) {
            return .clearRefused
        }
        let event: EventId
        do {
            let received = try await context.sender.send(
                SendMessage(roomId: payload.room, eventType: frozen.wireType, txnId: payload.transaction, content: frozen.content),
                scope: context.device.scope, options: SendOptions(priority: .userInitiated, trace: trace))
            event = received.value.eventId
        } catch .rejected(.duplicateAnnotation, status: 400) where Self.isAnnotation(payload) {
            return .duplicateAnnotation
        } catch {
            return try Self.refusal(error)
        }
        if case .fail = SendCrashPoints.afterPutBeforeRecord.reach() {
            throw .classified(.ownershipLost)
        }
        return .sent(event)
    }

    /// Whether the item is an annotation (`m.reaction`, whose relation is always `m.annotation`, DC 8.4).
    private static func isAnnotation(_ payload: SendRoomEventPayload) -> Bool {
        payload.eventType.rawValue == "m.reaction"
    }

    /// The answer of a refusal: `refused` with the limit the error carries, else the failure thrown for the engine.
    private static func refusal(_ failure: NetworkFailure) throws(RemoteFailure) -> SendResponse {
        guard let limited = SendFailure(limitOf: failure) else {
            throw RemoteFailure(failure)
        }
        return .refused(limited)
    }

    /// The options of the step's reads: the caller (the engine) owns retries.
    private static func readOptions(_ trace: TraceID) -> ReadOptions {
        ReadOptions(base: SendOptions(priority: .userInitiated, trace: trace))
    }
}

private extension MediaTransfer {
    /// Both requests are empty. Either ID can serve either part. Keep each expiry with its ID and commit the
    /// pair before transferring bytes. On a failed step any uncommitted reservation expires unused, as after a
    /// lost response. Retries of a single expired ID still use one request.
    func reservePair(trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        let result = await withTrackedTaskGroup(in: context.time.activity, of: Result<MediaCreation, RemoteFailure>.self) {
            group -> Result<SendResponse, RemoteFailure> in
            for _ in 0..<2 {
                group.addTask("sync.send.reserveMedia") {
                    do throws(RemoteFailure) {
                        return .success(try await create(trace: trace))
                    } catch {
                        return .failure(error)
                    }
                }
            }
            guard let first = await group.next(), let second = await group.next() else {
                return .failure(.classified(.localFault))
            }
            switch (first, second) {
            case (.success(.refused(let reason)), _), (_, .success(.refused(let reason))):
                return .success(.refused(reason))
            case (.failure(let error), _), (_, .failure(let error)):
                return .failure(error)
            case (.success(.unrecognized), _), (_, .success(.unrecognized)):
                return .success(.createUnrecognized)
            case (.success(.created(let thumbnail)), .success(.created(let original))):
                guard thumbnail.uri != original.uri else { return .failure(.classified(.protocolViolation)) }
                return .success(.reservedPair(thumbnail: thumbnail, original: original))
            }
        }
        return try result.get()
    }
}

/// The crash points of the send pipeline (DC 20.3; armed only in debug builds).
enum SendCrashPoints {
    /// After the freezing commit, before the `PUT` (BB-A12).
    static let afterFreezeBeforePut = CrashPoint("send.afterFreezeBeforePut")
    /// After the server accepted the `PUT`, before its recording commits (BB-A15).
    static let afterPutBeforeRecord = CrashPoint("send.afterPutBeforeRecord")
}
