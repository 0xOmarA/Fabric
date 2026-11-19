package import FabricAPI
package import FabricCore
package import FabricJSON
package import FabricStore
package import FabricWork
internal import Foundation
internal import os

/// `edge.profilePhoto` (ES 3.2, EI 1.34; `profile.yaml`, `content-repo.yaml`): sets the user's own profile photo as
/// one durable intent, the upload and the `avatar_url` write together.
///
/// The picture was copied into the account's `staging/profile-photo/` folder before the intent was written
/// (`ProfilePhotoStaging`), so a kill at any point resumes from the committed payload:
///
/// | step | placement | does |
/// |---|---|---|
/// | `prepare` | remote | asks the account-management policy whether `avatar_url` may be set (owner decision 15; a withheld change ends `notPermittedByServer`), compares the file with the server's `m.upload.size` (a larger one ends `M_TOO_LARGE`, nothing sent), then `POST /_matrix/media/v1/create` for the content URI; a server without `create` (`M_UNRECOGNIZED`) gets a plain upload |
/// | `upload` | remote | `PUT /_matrix/media/v3/upload/{serverName}/{mediaId}` to the created URI (idempotent, so a resend after a lost response reuses the same `mxc`), or `POST /_matrix/media/v3/upload` |
/// | `setAvatar` | remote | crash point `profilePhoto.afterUpload`, then `PUT /profile/{userId}/avatar_url` with the uploaded `mxc`; the recording transaction succeeds the intent, and once it committed the staged copy is deleted (`recordedEnd`) |
///
/// A profile photo is public, so the bytes are uploaded unencrypted. The intent runs in `.serial(.profile)`, ordered
/// with the user's profile edits (`edge.profileEdit`) and never behind an identity operation, a password change or a
/// device's removal, which run in `.serial(.accountSecurity)`. Removing the photo is `edge.profileEdit`'s `remove` of
/// `avatar_url`.
///
/// ```swift
/// try kinds.register(ProfilePhotoKind(context: photoContext))
/// ```
package struct ProfilePhotoKind: IntentKind {
    /// `edge.profilePhoto`.
    package static let id = IntentKindID("edge.profilePhoto")
    /// The user is waiting (EI 1.34).
    package static let profile = RetryProfile.userVisible
    /// The checks and the content URI come first.
    package static let initialStep = ProfilePhotoStep.prepare
    /// Nothing asks the user: every request authenticates with the access token.
    package static let userParking = UserParking.never
    /// `.serial(.profile)` only.
    package static let permittedLanes: Set<LaneKind> = [.profile]
    /// One payload encoding so far.
    package static let payloadVersions = DeclaredPayloadVersions.firstOnly

    /// The crash point between the recorded upload and the `avatar_url` write.
    package static let afterUpload = CrashPoint("profilePhoto.afterUpload")

    /// The account's coordinator, transfers, staging folder and stored facts.
    private let context: ProfilePhotoContext

    /// The kind of one account.
    package init(context: ProfilePhotoContext) {
        self.context = context
    }

    /// Every step is one request. `prepare` asks for a new URI, which is harmless to repeat, and `setAvatar` writes a
    /// value; an upload to a server-allocated URI cannot be told apart from a lost one, so `upload` is verified, and its
    /// read-back finds nothing, which sends it again.
    package func placement(of step: ProfilePhotoStep) -> StepPlacement {
        switch step {
        case .prepare, .setAvatar: .remote(.idempotent, .response)
        case .upload: .remote(.requiresVerification, .response)
        }
    }

    /// The profile's lane.
    package func lane(for payload: ProfilePhotoPayload) -> Lane {
        .serial(.profile)
    }

    /// No local step.
    package func runLocal(_ step: ProfilePhotoStep, _ payload: ProfilePhotoPayload, in txn: inout WriteTransaction) throws(StoreFailure)
        -> StepResult<ProfilePhotoStep, ProfilePhotoPayload>
    {
        .failed(.localFault)
    }

    /// The step's one request.
    package func runRemote(_ step: ProfilePhotoStep, _ payload: ProfilePhotoPayload, trace: TraceID) async throws(RemoteFailure)
        -> ProfilePhotoResponse
    {
        switch step {
        case .prepare: try await prepare(payload, trace: trace)
        case .upload: try await upload(payload, trace: trace)
        case .setAvatar: try await setAvatar(payload, trace: trace)
        }
    }

    /// Records the step's answer.
    package func record(
        _ step: ProfilePhotoStep, _ response: ProfilePhotoResponse, _ payload: ProfilePhotoPayload, in txn: inout WriteTransaction
    ) throws(StoreFailure) -> StepResult<ProfilePhotoStep, ProfilePhotoPayload> {
        switch (step, response) {
        case (.prepare, .withheld(let refusal)):
            Log.identity.notice("the profile photo is withheld by the server: \(cases: refusal)")
            return .failed(.notPermittedByServer)
        case (.prepare, .tooLarge):
            return .failed(ProfilePhotoKind.tooLarge)
        case (.prepare, .created(let uri)):
            return .next(.upload, payload.with(.created(uri)))
        case (.prepare, .createUnrecognized):
            return .next(.upload, payload.with(.direct))
        case (.upload, .uploaded(let uri)):
            return .next(.setAvatar, payload.with(.uploaded(uri)))
        case (.setAvatar, .avatarSet):
            return .succeeded
        case (.prepare, .uploaded), (.prepare, .avatarSet), (.upload, _), (.setAvatar, _):
            return .failed(.localFault)
        }
    }

    /// The intent ended and its transaction committed: the staged copy goes now, never inside the transaction, so a
    /// commit refused after the deletion can never leave a live intent whose upload has no file (C-17).
    package func recordedEnd(of step: ProfilePhotoStep, _ payload: ProfilePhotoPayload) {
        context.staging.remove(payload.photo)
    }

    /// Every rejection is a failure the user sees.
    package func interpret(_ rejection: ErrorCode, at step: ProfilePhotoStep) -> RejectionMeaning {
        .failure
    }

    /// Nothing reads an upload back: a possibly lost one goes again (to the same created URI, or to a new one).
    package func verify(_ step: ProfilePhotoStep, _ payload: ProfilePhotoPayload, trace: TraceID) async -> VerificationOutcome<ProfilePhotoResponse> {
        .absent
    }

    /// Not an observation kind.
    package func isObserved(_ step: ProfilePhotoStep, _ payload: ProfilePhotoPayload, in snapshot: borrowing ReadTransaction) throws(StoreFailure)
        -> ObservationState
    {
        .notYet
    }

    /// The committed request goes again: the created URI, the uploaded URI and the staged file are all in the payload.
    package func resumption(of step: ProfilePhotoStep) -> Resumption<ProfilePhotoStep> {
        .resendCommittedBytes
    }

    /// How a picture over the stored `m.upload.size` ends, before any byte moves: the server's own refusal of such an
    /// upload, `M_TOO_LARGE`.
    package static var tooLarge: TerminalReason {
        MatrixErrorKind.tooLarge.recordedCode.map(TerminalReason.rejected) ?? .localFault
    }

    /// `prepare`: the policy, the size, then `create`.
    private func prepare(_ payload: ProfilePhotoPayload, trace: TraceID) async throws(RemoteFailure) -> ProfilePhotoResponse {
        switch await context.permissions.check(ProfilePhotoKind.avatarEdit, trace: trace) {
        case .permitted: break
        case .withheld(let refusal): return .withheld(refusal)
        case .unanswered(let failure): throw failure
        }
        if case .bytes(let limit) = await context.limit.storedUploadLimit(), payload.photo.byteCount > UInt64(clamping: max(limit, 0)) {
            return .tooLarge
        }
        guard case .pending = payload.upload else {
            throw .classified(.localFault)
        }
        do throws(NetworkFailure) {
            let created = try await context.sender.send(CreateContent(), scope: context.scope, options: SendOptions(trace: trace))
            return .created(created.value.contentUri)
        } catch .rejected(.unrecognized, status: _) {
            return .createUnrecognized
        } catch {
            throw RemoteFailure(operation: error)
        }
    }

    /// `upload`: the staged copy, unencrypted, to the created URI or to a URI the server allocates.
    private func upload(_ payload: ProfilePhotoPayload, trace: TraceID) async throws(RemoteFailure) -> ProfilePhotoResponse {
        let file = context.staging.stagedFile(payload.photo)
        let operation: UploadOperation
        switch payload.upload {
        case .created(let uri): operation = .toCreated(UploadContentToMXC(serverName: uri.server, mediaId: uri.mediaId, file: file))
        case .direct: operation = .direct(UploadContent(file: file))
        case .pending, .uploaded: throw .classified(.localFault)
        }
        do throws(NetworkFailure) {
            let receipt = try await context.transfers.upload(
                UploadRequest(scope: context.scope, operation: operation, options: SendOptions(trace: trace)),
                progress: TransferID(owner: payload.photo.name, part: .original))
            return .uploaded(receipt.uri)
        } catch {
            throw RemoteFailure(operation: error)
        }
    }

    /// `setAvatar`: `avatar_url` to the uploaded URI.
    private func setAvatar(_ payload: ProfilePhotoPayload, trace: TraceID) async throws(RemoteFailure) -> ProfilePhotoResponse {
        if case .fail = ProfilePhotoKind.afterUpload.reach() {
            throw .classified(.outcomeUnknown)
        }
        guard case .uploaded(let uri) = payload.upload else {
            throw .classified(.localFault)
        }
        let content = JSONObject(members: [JSONObject.Member(key: JSONKey(ProfileKey.avatarURL), value: uri.jsonValue())])
        do throws(NetworkFailure) {
            _ = try await context.sender.send(
                SetProfileField(userId: context.user, keyName: ProfileKey.avatarURL, content: content), scope: context.scope,
                options: SendOptions(trace: trace))
            return .avatarSet
        } catch {
            throw RemoteFailure(operation: error)
        }
    }

    /// The edit whose permission the photo needs: setting `avatar_url`.
    private static let avatarEdit = ProfileEditOperation.set(field: ProfileKey.avatarURL, value: .string(""))
}

/// What the photo kind of one account works with.
package struct ProfilePhotoContext: Sendable {
    /// The request coordinator.
    package let sender: any RequestSender
    /// The coordinator's uploads.
    package let transfers: any TransferSender
    /// The account.
    package let account: AccountKey
    /// The account's user.
    package let user: UserId
    /// Where the pictures wait for their upload.
    package let staging: ProfilePhotoStaging
    /// The account's stored server facts, which the policy reads.
    package let facts: any StoredServerFactsSource
    /// The server's `m.upload.size`, as last stored.
    package let limit: any StoredUploadLimitSource

    /// A context of its parts.
    package init(
        sender: any RequestSender, transfers: any TransferSender, account: AccountKey, user: UserId, staging: ProfilePhotoStaging,
        facts: any StoredServerFactsSource, limit: any StoredUploadLimitSource
    ) {
        self.sender = sender
        self.transfers = transfers
        self.account = account
        self.user = user
        self.staging = staging
        self.facts = facts
        self.limit = limit
    }

    /// The account's request scope.
    var scope: RequestScope {
        .account(account)
    }

    /// What the account's server allows.
    var permissions: ServerAccountPermissions {
        ServerAccountPermissions(stored: facts, sender: sender, scope: scope)
    }
}

/// The server's largest upload as the account's stored facts know it (`GET /media/config`'s `m.upload.size`).
package protocol StoredUploadLimitSource: Sendable {
    /// The limit last stored.
    func storedUploadLimit() async -> UploadSizeLimit
}

/// The server's `m.upload.size`.
package enum UploadSizeLimit: Sendable, Equatable {
    /// The server states this many bytes.
    case bytes(Int64)
    /// Not known (never read, or the server states none): the server's own refusal decides.
    case unknown
}

/// The steps of a profile photo intent.
package enum ProfilePhotoStep: String, IntentStep {
    /// The policy, the size and `POST /media/v1/create`.
    case prepare
    /// The upload of the staged picture.
    case upload
    /// `PUT /profile/{userId}/avatar_url`.
    case setAvatar
}

/// What a step of a profile photo intent got.
package enum ProfilePhotoResponse: Sendable, Equatable {
    /// The account's server withholds `avatar_url`; nothing was sent.
    case withheld(ServerRefusal)
    /// The picture is larger than the server's `m.upload.size`; nothing was sent.
    case tooLarge
    /// The server created this content URI.
    case created(MxcUri)
    /// The server does not know `create`: upload with a server-allocated URI.
    case createUnrecognized
    /// The picture is at this URI.
    case uploaded(MxcUri)
    /// The profile names it.
    case avatarSet
}

/// The persisted state of one profile photo intent: the staged picture and how far its upload got.
///
/// JSON form `{"photo": {"name": n, "bytes": b, "type": t}, "upload": {"state": s, "uri": u}}`.
package struct ProfilePhotoPayload: IntentPayload {
    /// The staged picture.
    package let photo: StagedPhoto
    /// How far the upload got.
    package let upload: PhotoUploadState

    /// A new photo intent of `photo`, nothing uploaded yet.
    package init(_ photo: StagedPhoto) {
        self.init(photo: photo, upload: .pending)
    }

    /// A payload of its parts.
    package init(photo: StagedPhoto, upload: PhotoUploadState) {
        self.photo = photo
        self.upload = upload
    }

    /// The same photo with `upload`.
    func with(_ upload: PhotoUploadState) -> ProfilePhotoPayload {
        ProfilePhotoPayload(photo: photo, upload: upload)
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        photo = try json.decode(StagedPhoto.self, at: "photo")
        upload = try json.decode(PhotoUploadState.self, at: "upload")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["photo": photo.jsonValue(), "upload": upload.jsonValue()]
    }
}

/// A picture copied into the account's `staging/profile-photo/` folder.
package struct StagedPhoto: Sendable, Equatable, JSONCodable {
    /// The file's name in the folder.
    package let name: String
    /// Its exact length, sent as `Content-Length`.
    package let byteCount: UInt64
    /// Its MIME type, sent as `Content-Type`.
    package let contentType: String

    /// A staged picture.
    package init(name: String, byteCount: UInt64, contentType: String) {
        self.name = name
        self.byteCount = byteCount
        self.contentType = contentType
    }

    /// Decodes `{"name": n, "bytes": b, "type": t}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        name = try json.decode(String.self, at: "name")
        let bytes = try json.decode(Int64.self, at: "bytes")
        guard bytes >= 0 else {
            throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.profilePhoto.bytes")))
        }
        byteCount = UInt64(bytes)
        contentType = try json.decode(String.self, at: "type")
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        ["name": .string(name), "bytes": Int64(clamping: byteCount).jsonValue(), "type": .string(contentType)]
    }
}

/// How far a profile photo's upload got.
package enum PhotoUploadState: Sendable, Equatable, JSONCodable {
    /// Nothing asked yet.
    case pending
    /// The server created this URI; the bytes go there.
    case created(MxcUri)
    /// The server does not know `create`; the bytes go to a URI it allocates.
    case direct
    /// The bytes are at this URI.
    case uploaded(MxcUri)

    /// Decodes `{"state": s}` or `{"state": s, "uri": u}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "state") {
        case "pending": self = .pending
        case "created": self = .created(try json.decode(MxcUri.self, at: "uri"))
        case "direct": self = .direct
        case "uploaded": self = .uploaded(try json.decode(MxcUri.self, at: "uri"))
        default: throw JSONDecodingError(.constraint(JSONConstraintViolation(rule: "edge.profilePhoto.upload")))
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .pending: ["state": "pending"]
        case .created(let uri): ["state": "created", "uri": uri.jsonValue()]
        case .direct: ["state": "direct"]
        case .uploaded(let uri): ["state": "uploaded", "uri": uri.jsonValue()]
        }
    }
}

/// The account's `staging/profile-photo/` folder: the pictures of profile photo intents, each named by its intent's
/// ID, written before the intent and deleted when the intent ends. The folder sits apart from the staged message media,
/// whose sweep (DC 12.5) reads only the files directly under `staging/`.
///
/// Settings stages a picture outside the owner, after reads it awaits, so a logout's wipe can retire the account
/// directory first (EI 1.11): the folder is created when missing but never with the account directory
/// (`AccountFolder`), and a picture staged after the wipe is not written, instead of bringing the directory back with
/// the user's picture in it while the other process's journal waits on its wipe lease (backbone 3.1, CR-W13-71).
package struct ProfilePhotoStaging: Sendable {
    /// The folder.
    package let folder: AccountFolder

    /// The folder under the account's staging folder `staging`.
    package init(staging: AccountFolder) {
        folder = staging.appending("profile-photo")
    }

    /// The upload body of `photo`.
    func stagedFile(_ photo: StagedPhoto) -> StagedFile {
        StagedFile(url: url(of: photo.name), byteCount: photo.byteCount, contentType: photo.contentType)
    }

    /// Copies `bytes` of type `contentType` into the folder as `name`, written to disk before it returns, so the intent
    /// that names it can be committed next.
    package func stage(_ bytes: [UInt8], named name: String, contentType: String) throws(PhotoStagingFailure) -> StagedPhoto {
        do {
            try folder.create(.userOnly)
            let url = url(of: name)
            try Data(bytes).write(to: url, options: [.atomic])
            let handle = try FileHandle(forUpdating: url)
            defer { try? handle.close() }
            try handle.synchronize()
        } catch {
            Log.identity.error("a profile photo could not be staged: \(cases: error)")
            throw .notWritten
        }
        return StagedPhoto(name: name, byteCount: UInt64(bytes.count), contentType: contentType)
    }

    /// Deletes the staged copy of `photo`; one already gone is left as it is.
    package func remove(_ photo: StagedPhoto) {
        try? FileManager.default.removeItem(at: url(of: photo.name))
    }

    /// The staged names in the folder.
    package func names() -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.url.path(percentEncoded: false))) ?? []).sorted()
    }

    /// The file of `name`.
    private func url(of name: String) -> URL {
        folder.url.appending(path: name, directoryHint: .notDirectory)
    }
}

/// Why a picture could not be staged.
package enum PhotoStagingFailure: Error, Sendable, Equatable {
    /// The file could not be written to the account's staging folder.
    case notWritten
}
