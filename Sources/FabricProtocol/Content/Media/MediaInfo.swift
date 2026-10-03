package import FabricCore
package import FabricJSON

/// The `info` object of an image, video, audio, file, sticker or avatar content, and of a location's
/// thumbnail holder (spec `image_info.yaml` and the per-msgtype `info` objects).
///
/// One type serves every msgtype because the spec's objects are subsets of each other; fields a msgtype
/// does not define stay `absent`. Every measure is a `Declared*` value, so a bad `w`, `size` or `duration`
/// decodes as `invalid` instead of failing the message (ES 1.5.5, C93).
package struct MediaInfo: JSONCodable, Sendable, Hashable {
    /// The declared `w` and `h`.
    package var size: DeclaredSize
    /// The declared `size` in bytes.
    package var byteCount: DeclaredByteCount
    /// The declared `mimetype`.
    package var mimeType: DeclaredMimeType
    /// The declared `duration`.
    package var duration: DeclaredDuration
    /// `is_animated`, when given and a boolean.
    package var isAnimated: Bool?
    /// `thumbnail_url` of an unencrypted thumbnail.
    package var thumbnailUrl: MxcUri?
    /// `thumbnail_file` of an encrypted thumbnail.
    package var thumbnailFile: EncryptedFile?
    /// `thumbnail_info` describing the thumbnail.
    package var thumbnailInfo: ThumbnailInfo?
    /// Members this type does not model, including every invalid declaration, kept verbatim.
    package var extensions: JSONObject

    /// An info object; unspecified measures are absent.
    package init(
        size: DeclaredSize = .absent,
        byteCount: DeclaredByteCount = .absent,
        mimeType: DeclaredMimeType = .absent,
        duration: DeclaredDuration = .absent,
        isAnimated: Bool? = nil,
        thumbnailUrl: MxcUri? = nil,
        thumbnailFile: EncryptedFile? = nil,
        thumbnailInfo: ThumbnailInfo? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.size = size
        self.byteCount = byteCount
        self.mimeType = mimeType
        self.duration = duration
        self.isAnimated = isAnimated
        self.thumbnailUrl = thumbnailUrl
        self.thumbnailFile = thumbnailFile
        self.thumbnailInfo = thumbnailInfo
        self.extensions = extensions
    }

    /// Decodes an info object; only a non-object value fails.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        size = DeclaredSize.read(from: &fields)
        byteCount = DeclaredByteCount.read(from: &fields)
        mimeType = DeclaredMimeType.read(from: &fields)
        duration = DeclaredDuration.read(from: &fields)
        isAnimated = fields.lenient("is_animated", as: Bool.self)
        thumbnailUrl = fields.lenient("thumbnail_url", as: MxcUri.self)
        thumbnailFile = fields.lenient("thumbnail_file", as: EncryptedFile.self)
        thumbnailInfo = fields.lenient("thumbnail_info", as: ThumbnailInfo.self)
        extensions = try fields.extensions()
    }

    /// Encodes the info object.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        size.write(into: &writer)
        byteCount.write(into: &writer)
        mimeType.write(into: &writer)
        duration.write(into: &writer)
        writer.writeIfPresent("is_animated", isAnimated)
        writer.writeIfPresent("thumbnail_url", thumbnailUrl)
        writer.writeIfPresent("thumbnail_file", thumbnailFile)
        writer.writeIfPresent("thumbnail_info", thumbnailInfo)
        return writer.finish(extensions: extensions)
    }

    /// Where the thumbnail can be fetched from; an encrypted thumbnail wins over a plain one.
    package var thumbnailSource: MediaSource? {
        MediaSource(url: thumbnailUrl, file: thumbnailFile)
    }
}

/// The `thumbnail_info` object: the measures of a thumbnail (spec `thumbnail_info.yaml`).
package struct ThumbnailInfo: JSONCodable, Sendable, Hashable {
    /// The declared `w` and `h`.
    package var size: DeclaredSize
    /// The declared `size` in bytes.
    package var byteCount: DeclaredByteCount
    /// The declared `mimetype`.
    package var mimeType: DeclaredMimeType
    /// Members this type does not model, including every invalid declaration, kept verbatim.
    package var extensions: JSONObject

    /// A thumbnail description; unspecified measures are absent.
    package init(
        size: DeclaredSize = .absent,
        byteCount: DeclaredByteCount = .absent,
        mimeType: DeclaredMimeType = .absent,
        extensions: JSONObject = JSONObject()
    ) {
        self.size = size
        self.byteCount = byteCount
        self.mimeType = mimeType
        self.extensions = extensions
    }

    /// Decodes a thumbnail description; only a non-object value fails.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        size = DeclaredSize.read(from: &fields)
        byteCount = DeclaredByteCount.read(from: &fields)
        mimeType = DeclaredMimeType.read(from: &fields)
        extensions = try fields.extensions()
    }

    /// Encodes the thumbnail description.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        size.write(into: &writer)
        byteCount.write(into: &writer)
        mimeType.write(into: &writer)
        return writer.finish(extensions: extensions)
    }
}

/// Where a piece of media is fetched from: the plain `url` or the encrypted `file`.
///
/// An encrypted source wins when a content carries both, so a sender cannot make a client fetch the
/// plaintext copy of a file that is meant to be encrypted.
package enum MediaSource: Sendable, Hashable {
    /// An unencrypted `mxc://` URI.
    case plain(MxcUri)
    /// An encrypted attachment with its key.
    case encrypted(EncryptedFile)

    /// The source named by `url` and `file`, or `nil` when neither is usable.
    package init?(url: MxcUri?, file: EncryptedFile?) {
        switch (file, url) {
        case (.some(let file), _): self = .encrypted(file)
        case (.none, .some(let url)): self = .plain(url)
        case (.none, .none): return nil
        }
    }
}
