package import FabricCore
package import FabricJSON

/// The content of an `m.sticker` event (spec `stickers.md`).
package struct StickerContent: JSONCodable, Sendable, Hashable {
    /// The textual representation of the sticker.
    package var body: String
    /// The declared image metadata, when given and well formed.
    package var info: MediaInfo?
    /// The `mxc://` URI of the sticker image.
    package var url: MxcUri?
    /// The encrypted image, for stickers sent into encrypted rooms.
    package var file: EncryptedFile?
    /// `m.relates_to`, when given and well formed.
    package var relatesTo: RelatesToContent?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A sticker.
    package init(
        body: String,
        info: MediaInfo? = nil,
        url: MxcUri? = nil,
        file: EncryptedFile? = nil,
        relatesTo: RelatesToContent? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.body = body
        self.info = info
        self.url = url
        self.file = file
        self.relatesTo = relatesTo
        self.extensions = extensions
    }

    /// The sticker of a pack image (`image_packs.md`, "Sending stickers"): `body` is the image's `body`, or its
    /// shortcode when the body is absent or empty; `info` is the image's `info`, or an empty object, since
    /// `m.sticker` requires one; `url` is the image's. The picker sends it as an ordinary room event.
    package init(packImage image: ImagePackImage) {
        self.init(body: image.body.flatMap { $0.isEmpty ? nil : $0 } ?? image.shortcode, info: image.info ?? MediaInfo(), url: image.url)
    }

    /// Decodes a sticker; a missing `body` fails the item.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        body = try fields.required("body", as: String.self)
        info = fields.lenient("info", as: MediaInfo.self)
        url = fields.lenient("url", as: MxcUri.self)
        file = fields.lenient("file", as: EncryptedFile.self)
        relatesTo = fields.lenient("m.relates_to", as: RelatesToContent.self)
        extensions = try fields.extensions()
    }

    /// Encodes the sticker.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("body", body)
        writer.writeIfPresent("info", info)
        writer.writeIfPresent("url", url)
        writer.writeIfPresent("file", file)
        writer.writeIfPresent("m.relates_to", relatesTo)
        return writer.finish(extensions: extensions)
    }

    /// Where the image is fetched from; an encrypted source wins over a plain one.
    package var source: MediaSource? {
        MediaSource(url: url, file: file)
    }
}
