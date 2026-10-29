package import FabricCore
package import FabricJSON

/// The uploads of a send, as its payload carries them between the media steps (DC 12.5).
///
/// JSON form `{"none": true}` or `{"mode", "file", "thumbnail"}`.
package enum SendMedia: Sendable, Equatable, JSONCodable {
    /// A message without files.
    case none
    /// A media message's uploads.
    case files(MediaUploads)

    /// The uploads of a new send of `attachment`, before the encryption decision.
    init(_ attachment: SendAttachment) {
        switch attachment {
        case .none:
            self = .none
        case .media(let files):
            let thumbnail: ThumbnailUpload =
                switch files.thumbnail {
                case .none: .none
                case .some(let staged): .file(FileUpload(staged: staged, state: .pending, renewal: .original))
                }
            self = .files(MediaUploads(mode: .undecided, file: FileUpload(staged: files.file, state: .pending, renewal: .original), thumbnail: thumbnail))
        }
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json["file"] != nil else {
            self = .none
            return
        }
        self = .files(try MediaUploads(json: json))
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .none: ["none": true]
        case .files(let uploads): uploads.jsonValue()
        }
    }
}

/// The files of one media message and how far each got.
package struct MediaUploads: Sendable, Equatable, JSONCodable {
    /// Whether the files go up as ciphertext or as plaintext; decided once with the event's encryption decision.
    package let mode: UploadMode
    /// The attachment.
    package let file: FileUpload
    /// The thumbnail.
    package let thumbnail: ThumbnailUpload

    /// Uploads from their parts.
    package init(mode: UploadMode, file: FileUpload, thumbnail: ThumbnailUpload) {
        self.mode = mode
        self.file = file
        self.thumbnail = thumbnail
    }

    /// Decodes `{"mode", "file", "thumbnail"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        mode = try json.decode(UploadMode.self, at: "mode")
        file = try json.decode(FileUpload.self, at: "file")
        thumbnail = try json.decode(ThumbnailUpload.self, at: "thumbnail")
    }

    /// Encodes `{"mode", "file", "thumbnail"}`.
    package func jsonValue() -> JSONValue {
        ["mode": mode.jsonValue(), "file": file.jsonValue(), "thumbnail": thumbnail.jsonValue()]
    }

    /// The same files restarted for `mode`: every upload pending again (an upload of the other form is never
    /// reused, C94).
    func restarted(for mode: UploadMode) -> MediaUploads {
        let thumbnail: ThumbnailUpload =
            switch self.thumbnail {
            case .none: .none
            case .file(let upload), .skipped(let upload): .file(FileUpload(staged: upload.staged, state: .pending, renewal: .original))
            }
        return MediaUploads(mode: mode, file: FileUpload(staged: file.staged, state: .pending, renewal: .original), thumbnail: thumbnail)
    }

    /// Whether every file that goes up is uploaded.
    var complete: Bool {
        guard case .uploaded = file.state else {
            return false
        }
        switch thumbnail {
        case .none, .skipped: return true
        case .file(let upload):
            if case .uploaded = upload.state {
                return true
            }
            return false
        }
    }

    /// The step that moves the uploads on: a media ID to create, a thumbnail or the file to upload, or none.
    var nextStep: SendRoomEventStep? {
        if case .file(let upload) = thumbnail, case .pending = upload.state {
            return .createMedia
        }
        if case .pending = file.state {
            return .createMedia
        }
        if case .file(let upload) = thumbnail, upload.state.awaitsUpload {
            return .uploadThumbnail
        }
        if file.state.awaitsUpload {
            return .uploadFile
        }
        return nil
    }

    /// The same uploads with every file still without a media ID switched to `POST /upload`: the server does not
    /// recognise `create` (ES 1.3.8), so each part gets the URI the server allocates when its bytes arrive.
    func direct() -> MediaUploads {
        let thumbnail: ThumbnailUpload =
            switch self.thumbnail {
            case .file(let upload) where upload.state == .pending: .file(upload.with(.direct))
            case .none, .file, .skipped: self.thumbnail
            }
        let file = self.file.state == .pending ? self.file.with(.direct) : self.file
        return MediaUploads(mode: mode, file: file, thumbnail: thumbnail)
    }

    /// The total bytes that go up.
    var totalBytes: Int64 {
        let thumbnailBytes: Int64 =
            switch thumbnail {
            case .file(let upload): upload.staged.size
            case .none, .skipped: 0
            }
        let (total, overflow) = file.staged.size.addingReportingOverflow(thumbnailBytes)
        return overflow ? .max : total
    }

    /// The bytes already up.
    var uploadedBytes: Int64 {
        var done: Int64 = 0
        if case .file(let upload) = thumbnail, case .uploaded = upload.state {
            done = upload.staged.size
        }
        if case .uploaded = file.state {
            let (total, overflow) = done.addingReportingOverflow(file.staged.size)
            done = overflow ? .max : total
        }
        return done
    }

    /// The same uploads with the file's state replaced.
    func withFile(_ state: UploadState) -> MediaUploads {
        MediaUploads(mode: mode, file: file.with(state), thumbnail: thumbnail)
    }

    /// The same uploads with the file replaced.
    func withFile(_ file: FileUpload) -> MediaUploads {
        MediaUploads(mode: mode, file: file, thumbnail: thumbnail)
    }

    /// The same uploads with the thumbnail replaced.
    func withThumbnail(_ thumbnail: ThumbnailUpload) -> MediaUploads {
        MediaUploads(mode: mode, file: file, thumbnail: thumbnail)
    }
}

/// How a send's files go up (DC 12.5, C94).
package enum UploadMode: String, Sendable, Hashable, JSONCodable {
    /// The encryption decision has not been made yet.
    case undecided
    /// Encrypted room: the staged ciphertext as-is; the event carries its `EncryptedFile`.
    case ciphertext
    /// Room confirmed unencrypted: the staged ciphertext decrypted into a temporary file that the upload
    /// streams and deletes; the event carries the `url`.
    case plaintext

    /// Decodes the raw value.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let mode = UploadMode(rawValue: try json.string()) else {
            throw SendText.violation("sync.send.uploadMode")
        }
        self = mode
    }

    /// Encodes the raw value.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// One staged file and how far its upload got.
package struct FileUpload: Sendable, Equatable, JSONCodable {
    /// The staged ciphertext.
    package let staged: StagedUpload
    /// The upload's progress.
    package let state: UploadState
    /// Whether the media ID it goes to replaced one the server let expire (`unused_expires_at`, a `404 M_NOT_FOUND` on the
    /// upload), which bounds the replacements a server that answers every upload that way can cause (R181).
    package let renewal: MediaIdRenewal

    /// An upload from its parts.
    package init(staged: StagedUpload, state: UploadState, renewal: MediaIdRenewal) {
        self.staged = staged
        self.state = state
        self.renewal = renewal
    }

    /// Decodes `{"staged", "state", "renewal"?}`: a payload of version 3 or older has no `renewal` and holds an original
    /// media ID.
    package init(json: JSONView) throws(JSONDecodingError) {
        staged = try json.decode(StagedUpload.self, at: "staged")
        state = try json.decode(UploadState.self, at: "state")
        renewal = json["renewal"] == nil ? .original : try json.decode(MediaIdRenewal.self, at: "renewal")
    }

    /// Encodes `{"staged", "state"}`, with `"renewal"` only once the media ID was replaced, so an upload that never
    /// expired encodes as version 3 wrote it.
    package func jsonValue() -> JSONValue {
        var members = [JSONObject.Member(key: "staged", value: staged.jsonValue()), JSONObject.Member(key: "state", value: state.jsonValue())]
        if case .replacedExpired = renewal {
            members.append(JSONObject.Member(key: "renewal", value: renewal.jsonValue()))
        }
        return .object(JSONObject(members: members))
    }

    /// The same file with its progress replaced and its renewal kept.
    func with(_ state: UploadState) -> FileUpload {
        FileUpload(staged: staged, state: state, renewal: renewal)
    }

    /// What the server's expiry of this file's media ID leads to (R181; `content-repo.yaml` createContent and the 404 of
    /// uploadContentToMXC): an original ID is replaced once, the file pending again for a new `create`; an ID that
    /// already replaced an expired one is replaced again only when `retried` (the user's Try Again since the last
    /// failure), so a server that lets every ID expire at once never makes the send loop between `create` and the upload.
    func afterExpiry(retried: Bool) -> MediaIdExpiryOutcome {
        switch (renewal, retried) {
        case (.original, _), (.replacedExpired, true): .replace(FileUpload(staged: staged, state: .pending, renewal: .replacedExpired))
        case (.replacedExpired, false): .exhausted
        }
    }
}

/// Whether a file's media ID is its first or replaced one the server let expire (R181).
package enum MediaIdRenewal: String, Sendable, Hashable, JSONCodable {
    /// The first media ID `create` reserved for the file, or none yet.
    case original
    /// A media ID that replaced one the server let expire.
    case replacedExpired = "replaced"

    /// Decodes the raw value.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard let renewal = MediaIdRenewal(rawValue: try json.string()) else {
            throw SendText.violation("sync.send.renewal")
        }
        self = renewal
    }

    /// Encodes the raw value.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }
}

/// What an expired media ID leads to (`FileUpload.afterExpiry(retried:)`).
enum MediaIdExpiryOutcome: Sendable, Equatable {
    /// The file goes up again under a new media ID: this upload, pending and marked as replaced.
    case replace(FileUpload)
    /// The replacement expired too without the user retrying: the part fails (the file) or is left out (a thumbnail).
    case exhausted
}

/// A media ID `POST /_matrix/media/v1/create` reserved, and until when the server keeps it unused (`unused_expires_at`,
/// `content-repo.yaml` createContent: "the maximum POSIX millisecond timestamp to complete the upload").
package struct ReservedMedia: Sendable, Equatable {
    /// The `mxc://` URI the bytes go to.
    package let uri: MxcUri
    /// When the server lets the ID go unused.
    package let expiry: MediaIdExpiry

    /// A reservation from its parts.
    package init(uri: MxcUri, expiry: MediaIdExpiry) {
        self.uri = uri
        self.expiry = expiry
    }

    /// Whether the server's clock `now` passed the expiry: an unstated expiry or an unknown clock never has, and the
    /// server's `404 M_NOT_FOUND` then says it.
    func hasExpired(at now: Knowledge<ServerInstant>) -> Bool {
        guard case .at(let expiry) = expiry, case .known(let now) = now else {
            return false
        }
        return now >= expiry
    }
}

/// When a reserved media ID expires unused.
package enum MediaIdExpiry: Sendable, Hashable {
    /// The server stated no expiry (the field is optional), or the payload predates version 4.
    case unstated
    /// The server's `unused_expires_at`, on the homeserver's clock.
    case at(ServerInstant)

    /// The expiry of a `create` answer's `unused_expires_at`.
    init(unusedExpiresAt: Int64?) {
        self = unusedExpiresAt.map { .at(ServerInstant(milliseconds: $0)) } ?? .unstated
    }
}

/// A thumbnail's upload: none staged, one in progress, or one refused by the server.
package enum ThumbnailUpload: Sendable, Equatable, JSONCodable {
    /// The preparer staged no thumbnail.
    case none
    /// The staged thumbnail and its progress.
    case file(FileUpload)
    /// The server refused it; the message goes out without `thumbnail_info` and keeps its kind (C91).
    case skipped(FileUpload)

    /// Decodes `{"thumbnail": "none"}`, `{"thumbnail": "file", "upload"}` or `{"thumbnail": "skipped", "upload"}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "thumbnail") {
        case "none": self = .none
        case "file": self = .file(try json.decode(FileUpload.self, at: "upload"))
        case "skipped": self = .skipped(try json.decode(FileUpload.self, at: "upload"))
        default: throw SendText.violation("sync.send.thumbnail")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .none: ["thumbnail": "none"]
        case .file(let upload): ["thumbnail": "file", "upload": upload.jsonValue()]
        case .skipped(let upload): ["thumbnail": "skipped", "upload": upload.jsonValue()]
        }
    }
}

/// How far one file's upload got (backbone 4.5: the media ID `create` returned is persisted before the upload).
package enum UploadState: Sendable, Equatable, JSONCodable {
    /// No media ID yet.
    case pending
    /// A media ID is reserved, until its expiry; the bytes are not confirmed there yet.
    case created(ReservedMedia)
    /// The server does not recognise `create`: the bytes go up with `POST /upload` and the server allocates the
    /// URI (ES 1.3.8). An outcome-unknown repeat may orphan one media object; the event references only the URI
    /// of the answered upload.
    case direct
    /// The bytes live at this URI.
    case uploaded(MxcUri)

    /// Whether the upload step is next: a media ID is reserved, or the bytes go up without one.
    var awaitsUpload: Bool {
        switch self {
        case .created, .direct: true
        case .pending, .uploaded: false
        }
    }

    /// Decodes `{"upload": "<case>", "uri"}` (`direct` has no `uri`; `created` has `"expires"` when the server stated
    /// one, which a payload of version 3 or older never holds).
    package init(json: JSONView) throws(JSONDecodingError) {
        switch try json.decode(String.self, at: "upload") {
        case "pending": self = .pending
        case "created":
            let expiry: MediaIdExpiry =
                json["expires"] == nil ? .unstated : .at(ServerInstant(milliseconds: try json.decode(Int64.self, at: "expires")))
            self = .created(ReservedMedia(uri: try json.decode(MxcUri.self, at: "uri"), expiry: expiry))
        case "direct": self = .direct
        case "uploaded": self = .uploaded(try json.decode(MxcUri.self, at: "uri"))
        default: throw SendText.violation("sync.send.uploadState")
        }
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .pending: ["upload": "pending"]
        case .created(let reserved):
            switch reserved.expiry {
            case .unstated: ["upload": "created", "uri": reserved.uri.jsonValue()]
            case .at(let expiry): ["upload": "created", "uri": reserved.uri.jsonValue(), "expires": .number(JSONNumber(expiry.milliseconds))]
            }
        case .direct: ["upload": "direct"]
        case .uploaded(let uri): ["upload": "uploaded", "uri": uri.jsonValue()]
        }
    }
}
