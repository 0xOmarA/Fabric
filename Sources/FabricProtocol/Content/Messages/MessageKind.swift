package import FabricCore
package import FabricJSON

/// The msgtype of an `m.room.message` and the fields only that msgtype defines (spec
/// `instant_messaging.md`).
///
/// An open enum: a msgtype Fabric does not know is `.unknown(msgtype)`, shown from `body` alone, and its
/// other members stay in the message's `extensions`.
package enum MessageKind: Sendable, Hashable {
    /// `m.text`.
    case text(TextMessage)
    /// `m.emote`.
    case emote(TextMessage)
    /// `m.notice`.
    case notice(TextMessage)
    /// `m.image`.
    case image(MediaMessage)
    /// `m.video`.
    case video(MediaMessage)
    /// `m.audio`.
    case audio(MediaMessage)
    /// `m.file`.
    case file(MediaMessage)
    /// `m.location`.
    case location(LocationMessage)
    /// `m.server_notice`.
    case serverNotice(ServerNoticeMessage)
    /// `m.key.verification.request` sent in a room.
    case keyVerificationRequest(InRoomVerificationRequest)
    /// A msgtype Fabric does not know.
    case unknown(String)

    /// The `msgtype` wire value.
    package var msgtype: String {
        switch self {
        case .text: "m.text"
        case .emote: "m.emote"
        case .notice: "m.notice"
        case .image: "m.image"
        case .video: "m.video"
        case .audio: "m.audio"
        case .file: "m.file"
        case .location: "m.location"
        case .serverNotice: "m.server_notice"
        case .keyVerificationRequest: "m.key.verification.request"
        case .unknown(let value): value
        }
    }

    /// Reads the msgtype-specific members of a message from `fields`.
    package static func read(
        msgtype: String, from fields: inout ContentFields
    ) throws(JSONDecodingError) -> MessageKind {
        switch msgtype {
        case "m.text": .text(TextMessage.read(from: &fields))
        case "m.emote": .emote(TextMessage.read(from: &fields))
        case "m.notice": .notice(TextMessage.read(from: &fields))
        case "m.image": .image(MediaMessage.read(from: &fields))
        case "m.video": .video(MediaMessage.read(from: &fields))
        case "m.audio": .audio(MediaMessage.read(from: &fields))
        case "m.file": .file(MediaMessage.read(from: &fields))
        case "m.location": .location(try LocationMessage.read(from: &fields))
        case "m.server_notice": .serverNotice(try ServerNoticeMessage.read(from: &fields))
        case "m.key.verification.request": .keyVerificationRequest(try InRoomVerificationRequest.read(from: &fields))
        default: .unknown(msgtype)
        }
    }

    /// Writes the msgtype-specific members.
    package func write(into writer: inout ContentWriter) {
        switch self {
        case .text(let message), .emote(let message), .notice(let message): message.write(into: &writer)
        case .image(let message), .video(let message), .audio(let message), .file(let message):
            message.write(into: &writer)
        case .location(let message): message.write(into: &writer)
        case .serverNotice(let message): message.write(into: &writer)
        case .keyVerificationRequest(let request): request.write(into: &writer)
        case .unknown: break
        }
    }
}

/// The HTML-formatted form of a message body: `format` together with `formatted_body`.
///
/// Only a content that has both members has a formatted body; a lone `formatted_body` or `format` is
/// not usable on its own and stays in the extensions.
package struct FormattedBody: Sendable, Hashable {
    /// The format of `body`.
    package var format: MessageFormat
    /// The formatted text.
    package var body: String

    /// A formatted body.
    package init(format: MessageFormat = .customHTML, body: String) {
        self.format = format
        self.body = body
    }

    /// Reads `format` and `formatted_body`, taking them only when both are strings.
    package static func read(from fields: inout ContentFields) -> FormattedBody? {
        guard let format = fields.peek("format", as: MessageFormat.self),
            let body = fields.peek("formatted_body", as: String.self)
        else {
            return nil
        }
        fields.take("format", "formatted_body")
        return FormattedBody(format: format, body: body)
    }

    /// Writes `format` and `formatted_body`.
    package func write(into writer: inout ContentWriter) {
        writer.write("format", format)
        writer.write("formatted_body", body)
    }
}

/// A `format` of a formatted body.
package enum MessageFormat: OpenStringEnum {
    /// `org.matrix.custom.html`, the only format the spec defines.
    case customHTML
    /// A format Fabric does not know.
    case unknown(String)

    /// The known formats.
    package static var knownCases: [MessageFormat] { [.customHTML] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .customHTML: "org.matrix.custom.html"
        case .unknown(let value): value
        }
    }
}

/// The fields of `m.text`, `m.emote` and `m.notice`.
package struct TextMessage: Sendable, Hashable {
    /// The formatted body, when the message has one.
    package var formatted: FormattedBody?

    /// A text message.
    package init(formatted: FormattedBody? = nil) {
        self.formatted = formatted
    }

    /// Reads the formatted body.
    package static func read(from fields: inout ContentFields) -> TextMessage {
        TextMessage(formatted: FormattedBody.read(from: &fields))
    }

    /// Writes the formatted body.
    package func write(into writer: inout ContentWriter) {
        formatted?.write(into: &writer)
    }
}

/// The fields of `m.image`, `m.video`, `m.audio` and `m.file`.
///
/// Every field is lenient: a malformed `url` or `info` leaves a message that still shows its `body`, with
/// no source to fetch. Since 1.10 `body` is a caption when `filename` differs from it.
package struct MediaMessage: Sendable, Hashable {
    /// The `mxc://` URI of an unencrypted file.
    package var url: MxcUri?
    /// The description of an encrypted file.
    package var file: EncryptedFile?
    /// The original file name, when given.
    package var filename: String?
    /// The formatted caption, when given.
    package var caption: FormattedBody?
    /// The declared metadata.
    package var info: MediaInfo?

    /// A media message.
    package init(
        url: MxcUri? = nil,
        file: EncryptedFile? = nil,
        filename: String? = nil,
        caption: FormattedBody? = nil,
        info: MediaInfo? = nil
    ) {
        self.url = url
        self.file = file
        self.filename = filename
        self.caption = caption
        self.info = info
    }

    /// Where the file is fetched from; an encrypted source wins over a plain one.
    package var source: MediaSource? {
        MediaSource(url: url, file: file)
    }

    /// Reads the media members of a message.
    package static func read(from fields: inout ContentFields) -> MediaMessage {
        MediaMessage(
            url: fields.lenient("url", as: MxcUri.self),
            file: fields.lenient("file", as: EncryptedFile.self),
            filename: fields.lenient("filename", as: String.self),
            caption: FormattedBody.read(from: &fields),
            info: fields.lenient("info", as: MediaInfo.self))
    }

    /// Writes the media members.
    package func write(into writer: inout ContentWriter) {
        writer.writeIfPresent("url", url)
        writer.writeIfPresent("file", file)
        writer.writeIfPresent("filename", filename)
        caption?.write(into: &writer)
        writer.writeIfPresent("info", info)
    }
}

/// The fields of `m.location`.
package struct LocationMessage: Sendable, Hashable {
    /// The `geo:` URI (RFC 5870) as sent.
    package var geoUri: String
    /// The declared thumbnail metadata, when given.
    package var info: MediaInfo?

    /// A location message.
    package init(geoUri: String, info: MediaInfo? = nil) {
        self.geoUri = geoUri
        self.info = info
    }

    /// Reads the location members; a missing `geo_uri` fails the item.
    package static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> LocationMessage {
        LocationMessage(
            geoUri: try fields.required("geo_uri", as: String.self),
            info: fields.lenient("info", as: MediaInfo.self))
    }

    /// Writes the location members.
    package func write(into writer: inout ContentWriter) {
        writer.write("geo_uri", geoUri)
        writer.writeIfPresent("info", info)
    }
}

/// The fields of `m.server_notice` (spec `server_notices.md`).
package struct ServerNoticeMessage: Sendable, Hashable {
    /// The kind of notice.
    package var noticeType: ServerNoticeType
    /// How to reach the server administrator, when given.
    package var adminContact: String?
    /// Which limit a `usage_limit_reached` notice is about, when given.
    package var limitType: UsageLimitType?

    /// A server notice.
    package init(noticeType: ServerNoticeType, adminContact: String? = nil, limitType: UsageLimitType? = nil) {
        self.noticeType = noticeType
        self.adminContact = adminContact
        self.limitType = limitType
    }

    /// Reads the notice members; a missing `server_notice_type` fails the item.
    package static func read(from fields: inout ContentFields) throws(JSONDecodingError) -> ServerNoticeMessage {
        ServerNoticeMessage(
            noticeType: try fields.required("server_notice_type", as: ServerNoticeType.self),
            adminContact: fields.lenient("admin_contact", as: String.self),
            limitType: fields.lenient("limit_type", as: UsageLimitType.self))
    }

    /// Writes the notice members.
    package func write(into writer: inout ContentWriter) {
        writer.write("server_notice_type", noticeType)
        writer.writeIfPresent("admin_contact", adminContact)
        writer.writeIfPresent("limit_type", limitType)
    }
}

/// A `server_notice_type`.
package enum ServerNoticeType: OpenStringEnum {
    /// `m.server_notice.usage_limit_reached`.
    case usageLimitReached
    /// A notice type Fabric does not know.
    case unknown(String)

    /// The known notice types.
    package static var knownCases: [ServerNoticeType] { [.usageLimitReached] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .usageLimitReached: "m.server_notice.usage_limit_reached"
        case .unknown(let value): value
        }
    }
}

/// A `limit_type` of a usage-limit notice.
package enum UsageLimitType: OpenStringEnum {
    /// `monthly_active_user`.
    case monthlyActiveUser
    /// A limit type Fabric does not know.
    case unknown(String)

    /// The known limit types.
    package static var knownCases: [UsageLimitType] { [.monthlyActiveUser] }

    /// The wire value.
    package var wireValue: String {
        switch self {
        case .monthlyActiveUser: "monthly_active_user"
        case .unknown(let value): value
        }
    }
}
