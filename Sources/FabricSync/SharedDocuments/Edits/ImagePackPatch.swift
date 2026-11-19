package import FabricCore
package import FabricJSON
package import FabricProtocol

/// An edit of one `m.room.image_pack` state event (`image_packs.md`, DC 13.3): one change of one pack, merged onto the
/// latest copy so another editor's images, the pack's unknown keys and every image's unknown keys survive. A pack is
/// state that several admins edit, so it is a shared document like the pinned events, never a whole value built from
/// a stale copy.
package enum ImagePackPatch: Sendable, Hashable, JSONCodable {
    /// Creates the pack with no images and `description` as its `pack` object; a state key that already holds a pack
    /// fails the precondition (another editor took it), one whose pack was deleted (empty content) is reused.
    case create(ImagePackDescription)
    /// Sets or clears one member of the pack's `pack` object.
    case describe(ImagePackField)
    /// Adds an image under a shortcode the pack does not hold; a shortcode another image took fails the precondition.
    case addImage(NewPackImage)
    /// Renames an image's shortcode (any shortcode, malformed ones included, so they can be fixed) to a valid one the
    /// pack does not hold, keeping the image's position, URL, body, info and unknown keys.
    case renameImage(from: String, to: ImagePackShortcode)
    /// Sets or clears the `body` (description) of the image under the shortcode, keeping its position, URL, info and
    /// unknown keys; written at payload version 3 (`SharedDocumentEdit.minimumPayloadVersion`), so an older build holds
    /// it unread instead of failing it.
    case describeImage(String, body: String?)
    /// Removes the image under the shortcode.
    case removeImage(String)
    /// Deletes the pack: its event's content becomes `{}`, which a state event cannot drop, and which every reader
    /// treats as no pack (`ImagePackContent` requires `images`).
    case delete

    /// Decodes the tagged form.
    package init(json: JSONView) throws(JSONDecodingError) {
        let tagged = try TaggedJSON(json, rule: "imagePackPatch")
        switch (tagged.tag, tagged.parts.count) {
        case ("create", 1): self = .create(try ImagePackDescription(json: tagged.parts[0]))
        case ("describe", _): self = .describe(try ImagePackField(tagged: tagged))
        case ("addImage", 2): self = .addImage(try NewPackImage(shortcode: tagged.parts[0], image: tagged.parts[1]))
        case ("renameImage", 2): self = .renameImage(from: try tagged.parts[0].string(), to: try ImagePackShortcode(json: tagged.parts[1]))
        case ("removeImage", 1): self = .removeImage(try tagged.parts[0].string())
        case ("describeImage", 1): self = .describeImage(try tagged.parts[0].string(), body: nil)
        case ("describeImage", 2): self = .describeImage(try tagged.parts[0].string(), body: try tagged.parts[1].string())
        case ("delete", 0): self = .delete
        default: throw tagged.unknown()
        }
    }

    /// Encodes `["create", pack]`, `["describe", field, value?]`, `["addImage", shortcode, image]`,
    /// `["renameImage", from, to]`, `["describeImage", shortcode, body?]`, `["removeImage", shortcode]` or `["delete"]`.
    package func jsonValue() -> JSONValue {
        switch self {
        case .create(let description): ["create", .object(description.object)]
        case .describe(let field): .array(["describe"] + field.parts)
        case .addImage(let image): ["addImage", image.shortcode.jsonValue(), image.image.jsonValue()]
        case .renameImage(let from, let to): ["renameImage", .string(from), to.jsonValue()]
        case .removeImage(let shortcode): ["removeImage", .string(shortcode)]
        case .describeImage(let shortcode, let body): .array(["describeImage", .string(shortcode)] + (body.map { [JSONValue.string($0)] } ?? []))
        case .delete: ["delete"]
        }
    }
}

/// A shortcode as `image_packs.md` requires it on every write ("Clients SHOULD enforce this grammar when creating or
/// editing image packs"): `shortcode = 1*100shortcode_char`, `shortcode_char = ALPHA / DIGIT / "-" / "_"`, at most 100
/// bytes. Received packs may hold others, which are read and shown as they are (`ImagePackSuggestions`).
package struct ImagePackShortcode: Sendable, Hashable, JSONCodable {
    /// The most bytes a shortcode may have.
    package static let maximumBytes = 100

    /// The shortcode.
    package let rawValue: String

    /// Validates `text` against the grammar.
    package init(_ text: String) throws(ShortcodeViolation) {
        let bytes = Array(text.utf8)
        guard !bytes.isEmpty else {
            throw .empty
        }
        guard bytes.count <= Self.maximumBytes else {
            throw .tooLong(bytes: bytes.count)
        }
        if let invalid = text.unicodeScalars.first(where: { !Self.isShortcodeCharacter($0) }) {
            throw .invalidCharacter(invalid)
        }
        rawValue = text
    }

    /// Decodes and validates a shortcode string.
    package init(json: JSONView) throws(JSONDecodingError) {
        let text = try json.string()
        do throws(ShortcodeViolation) {
            try self.init(text)
        } catch {
            throw TaggedJSON.violation("imagePackShortcode")
        }
    }

    /// The shortcode as a JSON string.
    package func jsonValue() -> JSONValue {
        .string(rawValue)
    }

    /// Whether `scalar` is an ASCII letter, digit, `-` or `_`.
    private static func isShortcodeCharacter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar {
        case "a"..."z", "A"..."Z", "0"..."9", "-", "_": true
        default: false
        }
    }
}

/// Why a text is not a shortcode the grammar allows.
package enum ShortcodeViolation: Error, Sendable, Equatable {
    /// No characters.
    case empty
    /// More than 100 bytes (UTF-8), with the count.
    case tooLong(bytes: Int)
    /// A character other than an ASCII letter, a digit, `-` or `_`: the first one found.
    case invalidCharacter(Unicode.Scalar)
}

/// The `pack` object of a new pack: only the members its creator states.
package struct ImagePackDescription: Sendable, Hashable, JSONCodable {
    /// The object as written.
    package let object: JSONObject

    /// A description naming `displayName`, `avatar` and `usage` where given; `nil` members are left out, so the pack
    /// takes its room's name and avatar (`m.room.image_pack.yaml`) and offers every usage.
    package init(displayName: String?, avatar: MxcUri?, usage: [ImagePackUsage]?) {
        let info = ImagePackInfo(displayName: displayName, avatarUrl: avatar, usage: usage)
        guard case .object(let object) = info.jsonValue() else {
            self.object = JSONObject()
            return
        }
        self.object = object
    }

    /// Decodes the object.
    package init(json: JSONView) throws(JSONDecodingError) {
        object = try JSONObject(json: json)
    }

    /// The object.
    package func jsonValue() -> JSONValue {
        .object(object)
    }
}

/// One member of a pack's `pack` object, set to a value or cleared.
package enum ImagePackField: Sendable, Hashable {
    /// `display_name`; `nil` clears it, so the pack takes its room's name.
    case displayName(String?)
    /// `avatar_url`; `nil` clears it, so the pack takes its room's avatar.
    case avatar(MxcUri?)
    /// `usage`; `nil` clears it, so the pack offers every usage.
    case usage([ImagePackUsage]?)
    /// `attribution`; `nil` clears it.
    case attribution(String?)

    /// Decodes `["describe", field]` (cleared) or `["describe", field, value]`.
    init(tagged: TaggedJSON) throws(JSONDecodingError) {
        guard let name = tagged.parts.first.flatMap({ try? $0.string() }) else {
            throw tagged.unknown()
        }
        let value: JSONView? =
            switch tagged.parts.count {
            case 1: nil
            case 2: tagged.parts[1]
            default: throw tagged.unknown()
            }
        switch name {
        case "displayName": self = .displayName(try value.map { view throws(JSONDecodingError) in try view.string() })
        case "avatar": self = .avatar(try value.map { view throws(JSONDecodingError) in try MxcUri(json: view) })
        case "usage": self = .usage(try value.map { view throws(JSONDecodingError) in try [ImagePackUsage](json: view) })
        case "attribution": self = .attribution(try value.map { view throws(JSONDecodingError) in try view.string() })
        default: throw tagged.unknown()
        }
    }

    /// The tagged parts after `describe`: the field's name and, when set, its value.
    var parts: [JSONValue] {
        let name: JSONValue = .string(fieldName)
        return [name] + (value.map { [$0] } ?? [])
    }

    /// The field's name in the tagged form.
    private var fieldName: String {
        switch self {
        case .displayName: "displayName"
        case .avatar: "avatar"
        case .usage: "usage"
        case .attribution: "attribution"
        }
    }

    /// The key of the member in the `pack` object.
    var key: JSONKey {
        switch self {
        case .displayName: "display_name"
        case .avatar: "avatar_url"
        case .usage: "usage"
        case .attribution: "attribution"
        }
    }

    /// The member's value, `nil` when the field is cleared.
    var value: JSONValue? {
        switch self {
        case .displayName(let name): name.map(JSONValue.string)
        case .avatar(let uri): uri.map { $0.jsonValue() }
        case .usage(let usage): usage.map { $0.jsonValue() }
        case .attribution(let text): text.map(JSONValue.string)
        }
    }
}

/// An image to add to a pack: a valid shortcode and the image object (`url`, with `body` and `info` when known).
package struct NewPackImage: Sendable, Hashable {
    /// The shortcode it goes under.
    package let shortcode: ImagePackShortcode
    /// The image.
    package let image: ImagePackImage

    /// An image at `url` under `shortcode`, described by `body` and `info`.
    package init(shortcode: ImagePackShortcode, url: MxcUri, body: String?, info: MediaInfo?) {
        self.shortcode = shortcode
        image = ImagePackImage(shortcode: shortcode.rawValue, url: url, body: body, info: info)
    }

    /// Decodes the tagged parts.
    init(shortcode: JSONView, image: JSONView) throws(JSONDecodingError) {
        self.shortcode = try ImagePackShortcode(json: shortcode)
        self.image = try ImagePackImage(shortcode: self.shortcode.rawValue, json: image)
    }
}
