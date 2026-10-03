package import FabricCore
package import FabricJSON

/// The content of an `m.room.image_pack` state event (spec `image_packs.md`).
package struct ImagePackContent: JSONCodable, Sendable, Hashable {
    /// The images of the pack, in the order the sender wrote them.
    package var images: [ImagePackImage]
    /// The pack's own description, when given.
    package var pack: ImagePackInfo?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An image pack.
    package init(images: [ImagePackImage], pack: ImagePackInfo? = nil, extensions: JSONObject = JSONObject()) {
        self.images = images
        self.pack = pack
        self.extensions = extensions
    }

    /// Decodes an image pack; `images` is required, and an image that fails to decode fails the pack.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        guard let imagesView = fields.member("images") else {
            throw JSONDecodingError(.missingKey("images"))
        }
        images = try Self.decodeImages(imagesView)
        fields.take("images")
        pack = fields.lenient("pack", as: ImagePackInfo.self)
        extensions = try fields.extensions()
    }

    /// Encodes the image pack.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        let members = images.map { JSONObject.Member(key: JSONKey($0.shortcode), value: $0.jsonValue()) }
        writer.write("images", JSONValue.object(JSONObject(members: members)))
        writer.writeIfPresent("pack", pack)
        return writer.finish(extensions: extensions)
    }

    /// Decodes the `images` object member by member.
    private static func decodeImages(_ view: JSONView) throws(JSONDecodingError) -> [ImagePackImage] {
        var images: [ImagePackImage] = []
        for member in try view.members() {
            do {
                images.append(try ImagePackImage(shortcode: member.key.rawValue, json: member.value))
            } catch {
                throw error.prefixed(with: .key(member.key)).prefixed(with: .key("images"))
            }
        }
        return images
    }
}

/// One image of an image pack, named by its shortcode.
package struct ImagePackImage: Sendable, Hashable {
    /// The shortcode the image is used by, the key in `images`.
    package var shortcode: String
    /// The `mxc://` URI of the image.
    package var url: MxcUri
    /// A textual description.
    package var body: String?
    /// The declared image metadata.
    package var info: MediaInfo?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// An image.
    package init(
        shortcode: String, url: MxcUri, body: String? = nil, info: MediaInfo? = nil,
        extensions: JSONObject = JSONObject()
    ) {
        self.shortcode = shortcode
        self.url = url
        self.body = body
        self.info = info
        self.extensions = extensions
    }

    /// Decodes the image stored under `shortcode`; `url` is required.
    package init(shortcode: String, json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        self.shortcode = shortcode
        url = try fields.required("url", as: MxcUri.self)
        body = fields.lenient("body", as: String.self)
        info = fields.lenient("info", as: MediaInfo.self)
        extensions = try fields.extensions()
    }

    /// Encodes the image without its shortcode, which is the key it is stored under.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.write("url", url)
        writer.writeIfPresent("body", body)
        writer.writeIfPresent("info", info)
        return writer.finish(extensions: extensions)
    }
}

/// The `pack` object of an image pack.
package struct ImagePackInfo: JSONCodable, Sendable, Hashable {
    /// The name of the pack.
    package var displayName: String?
    /// The pack's avatar.
    package var avatarUrl: MxcUri?
    /// What the pack's images are used for.
    package var usage: [ImagePackUsage]?
    /// The credit for the pack's images.
    package var attribution: String?
    /// Members this type does not model, kept verbatim.
    package var extensions: JSONObject

    /// A pack description.
    package init(
        displayName: String? = nil, avatarUrl: MxcUri? = nil, usage: [ImagePackUsage]? = nil,
        attribution: String? = nil, extensions: JSONObject = JSONObject()
    ) {
        self.displayName = displayName
        self.avatarUrl = avatarUrl
        self.usage = usage
        self.attribution = attribution
        self.extensions = extensions
    }

    /// Decodes a pack description; every member is lenient.
    package init(json: JSONView) throws(JSONDecodingError) {
        var fields = try ContentFields(json)
        displayName = fields.lenient("display_name", as: String.self)
        avatarUrl = fields.lenient("avatar_url", as: MxcUri.self)
        usage = fields.lenient("usage", as: [ImagePackUsage].self)
        attribution = fields.lenient("attribution", as: String.self)
        extensions = try fields.extensions()
    }

    /// Encodes the pack description.
    package func jsonValue() -> JSONValue {
        var writer = ContentWriter()
        writer.writeIfPresent("display_name", displayName)
        writer.writeIfPresent("avatar_url", avatarUrl)
        writer.writeIfPresent("usage", usage)
        writer.writeIfPresent("attribution", attribution)
        return writer.finish(extensions: extensions)
    }
}

/// What an image pack is used for.
package enum ImagePackUsage: OpenStringEnum {
    /// `emoticon`: custom emoji.
    case emoticon
    /// `sticker`: stickers.
    case sticker
    /// A usage a later spec adds.
    case unknown(String)

    /// The known usages.
    package static var knownCases: [ImagePackUsage] { [.emoticon, .sticker] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .emoticon: "emoticon"
        case .sticker: "sticker"
        case .unknown(let value): value
        }
    }
}
