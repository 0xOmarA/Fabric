internal import FabricAPI
internal import FabricCore
internal import FabricE2EE
internal import FabricJSON
internal import FabricProtocol
internal import FabricStore
internal import FabricWork
internal import Foundation

/// The remote steps of `sync.sendRoomEvent` (DC 12.4, 12.5): each issues exactly one request built from the
/// committed payload, outside any transaction.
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
        case .createMedia: return try await createMedia(trace: trace)
        case .uploadThumbnail: return try await uploadThumbnail(payload, trace: trace)
        case .uploadFile: return try await uploadFile(payload, trace: trace)
        case .transmit: return try await transmit(payload, trace: trace)
        case .prepare, .awaitPrerequisites, .checkLimits, .prepareShares, .encrypt, .freeze: throw .classified(.localFault)
        }
    }

    /// `GET /rooms/{roomId}/state/m.room.encryption/?format=event`: 404 confirms the room unencrypted (C86).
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
        return .encryptionState(.event(TimelineEvent.decode(document.root, room: .container(payload.room))))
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

    /// `POST /_matrix/media/v1/create`: a media ID reserved for the next file (backbone 4.5). A server that does
    /// not recognise `create` (`M_UNRECOGNIZED`, or 404/405 without a Matrix body) gets `POST /upload` instead
    /// (ES 1.3.8), so its answer switches the files to direct uploads rather than failing the send.
    private func createMedia(trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        do {
            let received = try await context.sender.send(CreateContent(), scope: context.device.scope, options: SendOptions(trace: trace))
            return .created(received.value.contentUri)
        } catch .rejected(.unrecognized, status: _) {
            return .createUnrecognized
        } catch {
            return try Self.refusal(error)
        }
    }

    /// Uploads the thumbnail; a definitive refusal sends the message without it (C91).
    private func uploadThumbnail(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        guard case .files(let uploads) = payload.media, case .file(let thumbnail) = uploads.thumbnail else {
            throw .classified(.localFault)
        }
        do {
            switch try await upload(thumbnail, mode: uploads.mode, part: .thumbnail, payload: payload, trace: trace) {
            case .uploaded(let uri): return .uploaded(uri)
            case .refused: return .thumbnailSkipped
            }
        } catch .rejected, .classified(.permanent) {
            return .thumbnailSkipped
        }
    }

    /// Uploads the file.
    private func uploadFile(_ payload: SendRoomEventPayload, trace: TraceID) async throws(RemoteFailure) -> SendResponse {
        guard case .files(let uploads) = payload.media else {
            throw .classified(.localFault)
        }
        switch try await upload(uploads.file, mode: uploads.mode, part: .original, payload: payload, trace: trace) {
        case .uploaded(let uri): return .uploaded(uri)
        case .refused(let failure): return .refused(failure)
        }
    }

    /// One staged file with a known `Content-Length`: `PUT /_matrix/media/v3/upload/{server}/{mediaId}` to its
    /// created media ID, or `POST /_matrix/media/v3/upload` when the server does not recognise `create`; the
    /// ciphertext as-is, or its decryption in a 0600 temporary file deleted when this step ends (DC 12.5).
    private func upload(
        _ upload: FileUpload, mode: UploadMode, part: TransferPart, payload: SendRoomEventPayload, trace: TraceID
    ) async throws(RemoteFailure) -> UploadAnswer {
        let staged = upload.staged
        let plaintext: PlaintextUpload?
        let file: StagedFile
        switch mode {
        case .ciphertext:
            plaintext = nil
            file = staged.stagedFile(in: context.staging)
        case .plaintext:
            let decrypted = try PlaintextUpload.decrypt(staged, from: context.staging, into: context.temporary)
            plaintext = decrypted
            file = decrypted.file
        case .undecided:
            throw .classified(.localFault)
        }
        defer { plaintext?.remove() }
        let operation: UploadOperation
        switch upload.state {
        case .created(let uri): operation = .toCreated(UploadContentToMXC(serverName: uri.server, mediaId: uri.mediaId, file: file))
        case .direct: operation = .direct(UploadContent(file: file))
        case .pending, .uploaded: throw .classified(.localFault)
        }
        let request = UploadRequest(scope: context.device.scope, operation: operation, options: SendOptions(trace: trace))
        do {
            return .uploaded(try await context.transfers.upload(request, progress: TransferID(owner: payload.transaction.rawValue, part: part)).uri)
        } catch {
            guard let failure = SendFailure(limitOf: error) else {
                throw RemoteFailure(error)
            }
            return .refused(failure)
        }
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

/// What one file's upload came to.
private enum UploadAnswer {
    /// The file lives at this URI.
    case uploaded(MxcUri)
    /// The server refused it for a limit, which the item's failure keeps.
    case refused(SendFailure)
}

/// The crash points of the send pipeline (DC 20.3; armed only in debug builds).
enum SendCrashPoints {
    /// After the freezing commit, before the `PUT` (BB-A12).
    static let afterFreezeBeforePut = CrashPoint("send.afterFreezeBeforePut")
    /// After the server accepted the `PUT`, before its recording commits (BB-A15).
    static let afterPutBeforeRecord = CrashPoint("send.afterPutBeforeRecord")
}
