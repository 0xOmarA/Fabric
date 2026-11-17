internal import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import Foundation
internal import os

/// Sets a room's photo (DC 12.1 `sync.setRoomPhoto`; `m.room.avatar.yaml`, `content_repo.md` "an avatar the user wants
/// to use"): one image staged as ciphertext exactly as an attachment is (DC 12.5, no plaintext copy), uploaded, then
/// written as the room's `m.room.avatar` with the `url` the upload returned and `info` (`mimetype`, `size`, `w`, `h`).
///
/// Room state is never encrypted, so the image always goes up as plaintext, decrypted into a 0600 temporary file for
/// the upload's duration, even in an encrypted room. The uploads share `MediaTransfer` with the attachment send, so the
/// `M_UNRECOGNIZED` fallback to `POST /upload` (ES 1.3.8) and the expired media ID handling (R181) apply here too.
/// Removing the photo needs no kind of its own: it is a `SetStateCommand` of `m.room.avatar` with empty content.
///
/// The upload's recording queues the state write as a `sync.setState` intent on the room's lane in the same
/// transaction, with `SetStateKind`'s read-back and echo, and hands the staged file to `sync.stagedMedia`, so the
/// window's media repository imports the photo instead of downloading it. A relaunch between the upload and the write
/// therefore neither loses the write nor uploads again (R055, R184).
///
/// | Step | Placement | Does |
/// |------|-----------|------|
/// | `checkLimits` | local | the staged image exists and fits the server's `m.upload.size` (C91) |
/// | `createMedia` | remote | `POST /_matrix/media/v1/create`, kept with `unused_expires_at` |
/// | `uploadImage` | remote | the image's plaintext to the reserved ID (or `POST /upload`); its recording queues `sync.setState` |
///
/// A failure ends the intent as the owner's: it leaves the room's lane rather than holding the room's messages behind
/// a photo nobody can retry, and the sweep deletes its staged file (DC 12.5, 16).
///
/// ```swift
/// try kinds.register(SetRoomPhotoKind(context: context, creator: IntentCreator(kinds: kinds)))
/// ```
package struct SetRoomPhotoKind: IntentKind {
    /// `sync.setRoomPhoto`.
    package static let id = IntentKindID("sync.setRoomPhoto")
    /// The user sees it.
    package static let profile = RetryProfile.userVisible
    /// The first step.
    package static let initialStep = SetRoomPhotoStep.checkLimits
    /// Only the hour without a connection waits for the user: an act made offline that waited an hour is held, never
    /// done by itself (audit row 14, DESIGN 3.12.3).
    package static let userParking = UserParking.mayPark
    /// Held after an hour without a connection, as the person's messages are.
    package static func connectivityBound(on lane: LaneKind) -> ConnectivityBound? {
        ConnectivityBounds.personsAct
    }
    /// The room's lane.
    package static let permittedLanes: Set<LaneKind> = [.room]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The send pipeline's dependencies.
    let context: SendContext
    /// Creates the state write and the staged-media hold; its registry holds `SetStateKind` and `StagedMediaKind`.
    let creator: IntentCreator

    /// A kind over `context`, creating the follow-up intents through `creator`.
    package init(context: SendContext, creator: IntentCreator) {
        self.context = context
        self.creator = creator
    }

    /// See the table above.
    package func placement(of step: SetRoomPhotoStep) -> StepPlacement {
        switch step {
        case .checkLimits: .local(.ordinary)
        case .createMedia, .uploadImage: .remote(.idempotent, .response)
        }
    }

    /// The room's lane.
    package func lane(for payload: SetRoomPhotoPayload) -> Lane {
        .serial(.room(payload.command.room))
    }

    /// `checkLimits`: the staged image exists and is not larger than the server's stated limit.
    package func runLocal(_ step: SetRoomPhotoStep, _ payload: SetRoomPhotoPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SetRoomPhotoStep, SetRoomPhotoPayload>
    {
        guard case .checkLimits = step else {
            return .failed(.localFault)
        }
        let image = payload.upload.staged
        if case .bytes(let limit) = try context.uploadLimit.uploadLimit(in: txn), image.size > limit {
            return .failed(SendCodes.terminal(SendCodes.tooLarge))
        }
        guard FileManager.default.fileExists(atPath: image.url(in: context.staging).path(percentEncoded: false)) else {
            return .failed(.localFault)
        }
        return .next(payload.upload.state == .pending ? .createMedia : .uploadImage, payload)
    }

    /// `createMedia` or `uploadImage`.
    package func runRemote(_ step: SetRoomPhotoStep, _ payload: SetRoomPhotoPayload, trace: TraceID) async throws(RemoteFailure) -> RoomPhotoResponse {
        let transfer = MediaTransfer(context: context)
        switch step {
        case .checkLimits:
            throw .classified(.localFault)
        case .createMedia:
            switch try await transfer.create(trace: trace) {
            case .created(let reserved): return .created(reserved)
            case .unrecognized: return .createUnrecognized
            case .refused(let failure): return .refused(failure)
            }
        case .uploadImage:
            let progress = TransferID(owner: "photo-" + payload.command.image.name, part: .original)
            switch try await transfer.upload(payload.upload, mode: .plaintext, progress: progress, trace: trace) {
            case .uploaded(let uri):
                if case .fail = RoomPhotoCrashPoints.afterUploadBeforeRecord.reach() {
                    throw .classified(.ownershipLost)
                }
                return .uploaded(uri)
            case .expired: return .expired
            case .tooLarge: throw Self.tooLarge
            case .refused(let failure): return .refused(failure)
            }
        }
    }

    /// The failure of an image the server, or a proxy in front of it, refused as too large: the same `M_TOO_LARGE` the
    /// stated limit's check fails with.
    private static var tooLarge: RemoteFailure {
        (try? ErrorCode(SendCodes.tooLarge)).map(RemoteFailure.rejected) ?? .classified(.permanent)
    }

    /// Records a step's answer; the upload's queues the state write and the staged-media hold.
    package func record(_ step: SetRoomPhotoStep, _ response: RoomPhotoResponse, _ payload: SetRoomPhotoPayload, in txn: inout WriteTransaction)
        throws(StoreFailure) -> StepResult<SetRoomPhotoStep, SetRoomPhotoPayload>
    {
        switch (step, response) {
        case (.createMedia, .created(let reserved)):
            return .next(.uploadImage, payload.with(payload.upload.with(.created(reserved))))
        case (.createMedia, .createUnrecognized):
            return .next(.uploadImage, payload.with(payload.upload.with(.direct)))
        case (.uploadImage, .expired):
            switch payload.upload.afterExpiry(retried: false) {
            case .replace(let renewed): return .next(.createMedia, payload.with(renewed))
            case .exhausted: return .failed(SendCodes.terminal(SendCodes.notFound))
            }
        case (.uploadImage, .uploaded(let uri)):
            try queueStateWrite(of: payload.command, at: uri, in: &txn)
            return .succeeded
        case (.createMedia, .refused(let failure)), (.uploadImage, .refused(let failure)):
            return .failed(Self.reason(of: failure))
        default:
            return .failed(.localFault)
        }
    }

    /// The `m.room.avatar` write of the uploaded image on the room's lane, and the hold that keeps the staged file
    /// until the media repository imported it (`StagedMediaKind`). The write's key is the image's URI, so a recording
    /// that repeats queues it once.
    private func queueStateWrite(of command: SetRoomPhotoCommand, at uri: MxcUri, in txn: inout WriteTransaction) throws(StoreFailure) {
        let write: SetStateCommand
        do {
            write = SetStateCommand(room: command.room, eventType: try EventType("m.room.avatar"), stateKey: StateKey(""), content: command.avatar(at: uri))
        } catch {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "m.room.avatar is not a valid state type"))
        }
        _ = try creator.insert(
            NewIntent<SetStateKind>(
                id: IntentID.random(), payload: SetStatePayload(command: write, sent: .notYet),
                key: IdempotencyKey(kind: SetStateKind.id, naturalText: "roomPhoto:" + uri.rawValue), source: .internalWork, dependencies: [],
                trace: TraceID.random()),
            in: &txn)
        let image = FileUpload(staged: command.image, state: .uploaded(uri), renewal: .original)
        try StagedMediaKind.hold(MediaUploads(mode: .plaintext, file: image, thumbnail: .none), transaction: .generate(), creator: creator, in: &txn)
    }

    /// The terminal reason of a limit refusal: its error code (CR-W6-16); `MediaTransfer` refuses with nothing else.
    private static func reason(of failure: SendFailure) -> TerminalReason {
        switch failure {
        case .userLimited: SendCodes.terminal(SendFailure.userLimitCode)
        case .resourceLimited: SendCodes.terminal(SendFailure.resourceLimitCode)
        case .rejected, .noAnswer, .serverNotAnswering, .identityUnconfirmed, .encryptionUnsupported, .notJoined, .attachmentUnreadable, .targetGone,
            .localFault, .keptUnencrypted, .couldNotEncrypt:
            .localFault
        }
    }

    /// A definitive rejection is a failure.
    package func interpret(_ rejection: ErrorCode, at step: SetRoomPhotoStep) -> RejectionMeaning {
        .failure
    }

    /// Never asked: every remote step is confirmed by its response.
    package func verify(_ step: SetRoomPhotoStep, _ payload: SetRoomPhotoPayload, trace: TraceID) async -> VerificationOutcome<RoomPhotoResponse> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: SetRoomPhotoStep, _ payload: SetRoomPhotoPayload, in snapshot: borrowing ReadTransaction)
        throws(StoreFailure) -> ObservationState
    {
        .notYet
    }

    /// The same request again: `create` reserves another ID (the unused one expires on the server), and an upload goes
    /// to the same reserved ID unless it expired.
    package func resumption(of step: SetRoomPhotoStep) -> Resumption<SetRoomPhotoStep> {
        .resendCommittedBytes
    }

    /// Editable at every step: nothing of the room's state is written before the upload's recording queues the write,
    /// so a cancel at most leaves one unused media object on the server.
    package func editability(at step: SetRoomPhotoStep) -> Editability {
        .inPlace
    }

    /// The owner's: the photo leaves the room's lane, which a failed head would hold for good with nothing to retry it,
    /// and the sweep deletes its staged image.
    package func failing(_ payload: SetRoomPhotoPayload, because reason: TerminalReason, in txn: inout WriteTransaction) throws(StoreFailure)
        -> FailureHandling
    {
        Log.sync.notice("a room photo was not set: \(cases: reason)")
        return .handledByOwner(discarding: [])
    }
}

/// The crash point of `sync.setRoomPhoto` (DC 20.3; armed only in debug builds).
enum RoomPhotoCrashPoints {
    /// After the server stored the image, before the recording that queues the state write commits: the owner's run
    /// ends as a lost lease would, and the next one uploads to the same reserved ID again.
    static let afterUploadBeforeRecord = CrashPoint("photo.afterUploadBeforeRecord")
}

/// The steps of `sync.setRoomPhoto`.
package enum SetRoomPhotoStep: String, IntentStep {
    /// The staged image and the server's upload limit.
    case checkLimits
    /// `POST /_matrix/media/v1/create`.
    case createMedia
    /// `PUT /_matrix/media/v3/upload/{server}/{mediaId}` of the image's plaintext.
    case uploadImage
}

/// What a remote step of `sync.setRoomPhoto` returned.
package enum RoomPhotoResponse: Sendable {
    /// A media ID reserved, with its expiry.
    case created(ReservedMedia)
    /// The server does not recognise `create`: the image goes up with `POST /upload`.
    case createUnrecognized
    /// The image lives at this URI.
    case uploaded(MxcUri)
    /// The reserved media ID expired.
    case expired
    /// The server refused the media ID or the upload for a limit.
    case refused(SendFailure)
}

/// The persisted state of one `sync.setRoomPhoto`: the command and how far the image's upload got.
///
/// JSON form `{"command", "upload"}`.
package struct SetRoomPhotoPayload: IntentPayload {
    /// What to set.
    package let command: SetRoomPhotoCommand
    /// The image's upload.
    package let upload: FileUpload

    /// A payload from its parts.
    package init(command: SetRoomPhotoCommand, upload: FileUpload) {
        self.command = command
        self.upload = upload
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        command = try json.decode(SetRoomPhotoCommand.self, at: "command")
        upload = try json.decode(FileUpload.self, at: "upload")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["command": command.jsonValue(), "upload": upload.jsonValue()]
    }

    /// The same photo with the upload replaced.
    func with(_ upload: FileUpload) -> SetRoomPhotoPayload {
        SetRoomPhotoPayload(command: command, upload: upload)
    }
}

/// Sets a room's photo (DC 12.1 `sync.setRoomPhoto`): the room and the image the window staged as ciphertext
/// (`MediaPreparer`, ES 1.5.7), with its pixel size.
///
/// ```swift
/// let command = try Command(SetRoomPhotoCommand(room: room, image: staged, dimensions: .pixels(width: 512, height: 512)), lane: .serial(.room(room)), origin: .ui)
/// ```
package struct SetRoomPhotoCommand: CommandPayload {
    /// `sync.setRoomPhoto`.
    package static let kind = CommandKindID("sync.setRoomPhoto")
    /// One encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The room.
    package let room: RoomId
    /// The staged image, with its MIME type and plaintext size.
    package let image: StagedUpload
    /// Its size in pixels.
    package let dimensions: PhotoDimensions

    /// A command from its parts.
    package init(room: RoomId, image: StagedUpload, dimensions: PhotoDimensions) {
        self.room = room
        self.image = image
        self.dimensions = dimensions
    }

    /// Decodes `{"room", "image", "w"?, "h"?}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        room = try json.decode(RoomId.self, at: "room")
        image = try json.decode(StagedUpload.self, at: "image")
        if json["w"] == nil {
            dimensions = .unmeasured
        } else {
            dimensions = .pixels(width: try json.decode(Int64.self, at: "w"), height: try json.decode(Int64.self, at: "h"))
        }
    }

    /// Encodes `{"room", "image"}`, with `"w"` and `"h"` when measured.
    package func jsonValue() -> JSONValue {
        var members = [JSONObject.Member(key: "room", value: room.jsonValue()), JSONObject.Member(key: "image", value: image.jsonValue())]
        if case .pixels(let width, let height) = dimensions {
            members += [JSONObject.Member(key: "w", value: .number(JSONNumber(width))), JSONObject.Member(key: "h", value: .number(JSONNumber(height)))]
        }
        return .object(JSONObject(members: members))
    }

    /// The `m.room.avatar` content of the image uploaded to `uri`: `url` and `info` with `mimetype`, `size` and, when
    /// measured, `w` and `h` (`m.room.avatar.yaml`, `avatar_info`).
    func avatar(at uri: MxcUri) -> JSONObject {
        var info = [
            JSONObject.Member(key: "mimetype", value: .string(image.mimeType)), JSONObject.Member(key: "size", value: .number(JSONNumber(image.size))),
        ]
        if case .pixels(let width, let height) = dimensions {
            info += [JSONObject.Member(key: "w", value: .number(JSONNumber(width))), JSONObject.Member(key: "h", value: .number(JSONNumber(height)))]
        }
        return JSONObject(members: [JSONObject.Member(key: "url", value: .string(uri.rawValue)), JSONObject.Member(key: "info", value: .object(JSONObject(members: info)))])
    }
}

/// A room photo's size in pixels, as the preparer measured it.
package enum PhotoDimensions: Sendable, Hashable {
    /// The image's width and height.
    case pixels(width: Int64, height: Int64)
    /// Not measured: the event carries no `w` and `h`.
    case unmeasured
}

/// Imports `SetRoomPhotoCommand`: one intent on the room's lane.
struct SetRoomPhotoHandler: CommandHandler {
    /// The payload.
    typealias Payload = SetRoomPhotoCommand
    /// Creates the intent; its registry holds `SetRoomPhotoKind`.
    let creator: IntentCreator

    /// Creates the intent with the image's upload pending.
    func handle(_ command: ImportedCommand<SetRoomPhotoCommand>, in txn: inout WriteTransaction) throws(StoreFailure) {
        let payload = SetRoomPhotoPayload(command: command.payload, upload: FileUpload(staged: command.payload.image, state: .pending, renewal: .original))
        _ = try creator.insert(NewIntent<SetRoomPhotoKind>(command: command.context, payload: payload), in: &txn)
    }
}
