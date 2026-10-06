internal import FabricAPI
internal import FabricCore
package import FabricCrypto
package import FabricJSON
package import Foundation

/// The files a media send uploads (DC 12.5, ES 1.5.7): the attachment and its thumbnail, each staged as
/// ciphertext only, as ES's `MediaPreparer` produced them before the command existed.
///
/// FabricMedia's `MediaPlan` is the producer's view; the producing process maps it to this value, because
/// FabricSync sits beside FabricMedia, not above it. The command's content already holds `msgtype`, `body` and
/// `info` (size, mimetype, dimensions, duration and `thumbnail_info` when a thumbnail is staged); the send adds
/// `url` or `file`, and `thumbnail_url` or `thumbnail_file`, once the uploads finished, by the one encryption
/// decision of the event (C94).
///
/// JSON form `{"none": true}` or `{"file": <StagedUpload>, "thumbnail": <StagedUpload> | null}`.
package enum SendAttachment: Sendable, Equatable, JSONCodable {
    /// A message without files.
    case none
    /// A media message.
    case media(MediaFiles)

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        guard json["file"] != nil else {
            self = .none
            return
        }
        self = .media(try MediaFiles(json: json))
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        switch self {
        case .none: ["none": true]
        case .media(let files): files.jsonValue()
        }
    }
}

/// The staged files of one media message.
package struct MediaFiles: Sendable, Equatable, JSONCodable {
    /// The attachment.
    package let file: StagedUpload
    /// The thumbnail, when the preparer produced one; its absence never changes the message kind (C91).
    package let thumbnail: StagedUpload?

    /// Files from their parts.
    package init(file: StagedUpload, thumbnail: StagedUpload?) {
        self.file = file
        self.thumbnail = thumbnail
    }

    /// Decodes `{"file": ..., "thumbnail": ... | null}`.
    package init(json: JSONView) throws(JSONDecodingError) {
        file = try json.decode(StagedUpload.self, at: "file")
        thumbnail = try SendText.nullable(StagedUpload.self, at: "thumbnail", of: json)
    }

    /// Encodes `{"file": ..., "thumbnail": ... | null}`.
    package func jsonValue() -> JSONValue {
        ["file": file.jsonValue(), "thumbnail": thumbnail.map { $0.jsonValue() } ?? .null]
    }

    /// Every staged file, the thumbnail first (it is uploaded first, DC 12.5).
    var all: [StagedUpload] {
        (thumbnail.map { [$0] } ?? []) + [file]
    }
}

/// One file staged as `AttachmentCipher` output under `accounts/<key>/staging/` with a random leaf name
/// (EI 1.29): no plaintext copy exists anywhere in Fabric's storage (attack R2-NOTIFICATIONS-17).
///
/// The encryption (key, IV, ciphertext SHA-256) is sealed wherever it is persisted: in the inbox envelope, the
/// intent payload and nowhere else. JSON form `{"name": leaf, "size": bytes, "mimetype": text, "key": jwk,
/// "iv": b64, "sha256": b64}`.
package struct StagedUpload: Sendable, Equatable, JSONCodable {
    /// The random leaf name inside the staging folder (16 random bytes, no content address).
    package let name: String
    /// The exact byte count, the same for ciphertext and plaintext (AES-CTR adds nothing).
    package let size: Int64
    /// The plaintext's MIME type, the `Content-Type` of an upload into a room confirmed unencrypted.
    package let mimeType: String
    /// The key, IV and ciphertext hash.
    package let encryption: AttachmentEncryption

    /// A staged file from its parts; `name` must be a plain leaf name.
    package init(name: String, size: Int64, mimeType: String, encryption: AttachmentEncryption) throws(StagedNameError) {
        guard Self.isLeafName(name) else {
            throw .notALeafName
        }
        self.name = name
        self.size = size
        self.mimeType = mimeType
        self.encryption = encryption
    }

    /// Decodes the JSON form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let name = try json.decode(String.self, at: "name")
        guard Self.isLeafName(name) else {
            throw SendText.violation("sync.send.stagedName")
        }
        self.name = name
        size = try json.decode(Int64.self, at: "size")
        mimeType = try json.decode(String.self, at: "mimetype")
        encryption = try AttachmentKeyText.decode(json)
    }

    /// Encodes the JSON form.
    package func jsonValue() -> JSONValue {
        AttachmentKeyText.encode(self)
    }

    /// The file under `staging`.
    package func url(in staging: URL) -> URL {
        staging.appending(path: name, directoryHint: .notDirectory)
    }

    /// The ciphertext as an upload source.
    func stagedFile(in staging: URL) -> StagedFile {
        StagedFile(url: url(in: staging), byteCount: UInt64(clamping: size))
    }

    /// Whether `name` is one path component, never a way out of the staging folder.
    private static func isLeafName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\0")
    }
}

/// Why a staged file's name was refused.
package enum StagedNameError: Error, Sendable, Equatable {
    /// The name is empty, a dot entry, or contains a path separator.
    case notALeafName
}
