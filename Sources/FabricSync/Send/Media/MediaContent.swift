internal import FabricCore
internal import FabricJSON
internal import FabricStore

/// Completes a media message's content with its uploads (DC 12.5, spec "Sending encrypted attachments"): `file`
/// (an `EncryptedFile` with the media URI) for files uploaded as ciphertext, `url` for files uploaded as plaintext,
/// and the same for the thumbnail inside `info`. A thumbnail that is not uploaded (none staged, or refused by the
/// server) leaves `info` without `thumbnail_info`, `thumbnail_url` and `thumbnail_file`, and never changes the
/// message's `msgtype` (C91).
///
/// ```swift
/// let content = try MediaContent.complete(try OutgoingRows.content(of: record, in: txn), with: payload.media)
/// ```
enum MediaContent {
    /// The content to freeze for `media`; a message without files is returned unchanged.
    static func complete(_ content: JSONObject, with media: SendMedia) throws(StoreFailure) -> JSONObject {
        guard case .files(let uploads) = media else {
            return content
        }
        guard case .uploaded(let uri) = uploads.file.state else {
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a media send froze before its file was uploaded"))
        }
        var completed = content
        switch uploads.mode {
        case .ciphertext:
            completed["file"] = AttachmentKeyText.encryptedFile(uploads.file.staged.encryption, url: uri)
            completed["url"] = nil
        case .plaintext:
            completed["url"] = .string(uri.rawValue)
            completed["file"] = nil
        case .undecided:
            throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a media send froze without an upload mode"))
        }
        var info: JSONObject =
            switch completed["info"] {
            case .object(let object): object
            default: JSONObject()
            }
        info["thumbnail_url"] = nil
        info["thumbnail_file"] = nil
        switch uploads.thumbnail {
        case .file(let upload):
            guard case .uploaded(let thumbnailURI) = upload.state else {
                throw .constraint(ConstraintName(kind: .storeInvariant, detail: "a media send froze before its thumbnail was uploaded"))
            }
            switch uploads.mode {
            case .ciphertext: info["thumbnail_file"] = AttachmentKeyText.encryptedFile(upload.staged.encryption, url: thumbnailURI)
            case .plaintext, .undecided: info["thumbnail_url"] = .string(thumbnailURI.rawValue)
            }
        case .none, .skipped:
            info["thumbnail_info"] = nil
        }
        completed["info"] = .object(info)
        return completed
    }
}
