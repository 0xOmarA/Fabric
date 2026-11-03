package import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricRichText

/// The message content of a prepared attachment (ES 1.5.7, `instant_messaging.md` 355 to 389), moved from the
/// interface's `MediaSends` so the interface and agent access build one content shape (AA 7.7, CR-W12-60, Law 18).
///
/// `msgtype` of its kind, `filename` the file name, `body` the caption (with `format` and `formatted_body` when it is
/// formatted) or else the file name, `m.mentions` the caption's (an empty object without one, `mentions.md` 51 to 54),
/// and `info` with the MIME type, the size, the dimensions, the duration and the thumbnail's info; the send adds `url` or
/// `file` (and the thumbnail's) once the uploads finished, by the event's one encryption decision (C94).
///
/// ```swift
/// let content = AttachmentContent.content(of: prepared, caption: .text(composerText.sent(by: own)))
/// ```
package enum AttachmentContent {
    /// The content of `prepared` with `caption`.
    package static func content(of prepared: PreparedAttachment, caption: AttachmentCaption) -> JSONObject {
        var info = JSONObject(members: [
            JSONObject.Member(key: "mimetype", value: .string(prepared.mimeType.rawValue)),
            JSONObject.Member(key: "size", value: .number(JSONNumber(prepared.size.value))),
        ])
        if case .pixels(let size) = prepared.geometry {
            info["w"] = .number(JSONNumber(Int64(size.width)))
            info["h"] = .number(JSONNumber(Int64(size.height)))
        }
        if case .measured(let duration) = prepared.duration {
            info["duration"] = .number(JSONNumber(duration.milliseconds))
        }
        if case .staged(let thumbnail, let size) = prepared.thumbnail {
            info["thumbnail_info"] = .object(
                JSONObject(members: [
                    JSONObject.Member(key: "mimetype", value: "image/jpeg"),
                    JSONObject.Member(key: "size", value: .number(JSONNumber(thumbnail.size))),
                    JSONObject.Member(key: "w", value: .number(JSONNumber(Int64(size.width)))),
                    JSONObject.Member(key: "h", value: .number(JSONNumber(Int64(size.height)))),
                ]))
        }
        let text: [JSONObject.Member]
        switch caption {
        case .none:
            text = [
                JSONObject.Member(key: "body", value: .string(prepared.name.value)),
                JSONObject.Member(key: "m.mentions", value: MentionsContent().jsonValue()),
            ]
        case .text(let caption):
            let written = caption.messageContent(.text).jsonValue()
            let keys: Set<String> = ["body", "format", "formatted_body", "m.mentions"]
            text = members(of: written).filter { keys.contains($0.key.rawValue) }
        }
        return JSONObject(
            members: [JSONObject.Member(key: "msgtype", value: .string(prepared.kind.msgtype))] + text + [
                JSONObject.Member(key: "filename", value: .string(prepared.name.value)),
                JSONObject.Member(key: "info", value: .object(info)),
            ])
    }

    /// The members of an encoded content object (none for any other value, which content types never encode).
    private static func members(of value: JSONValue) -> [JSONObject.Member] {
        if case .object(let object) = value { object.members } else { [] }
    }
}

/// The caption of a media message (`instant_messaging.md` 355 to 389): none, or the composer's text, which then is the
/// message's `body` (and formatted body) while `filename` names the file. W14.7 decides which text becomes a caption;
/// this is where one goes.
package enum AttachmentCaption: Sendable, Hashable {
    /// No caption: `body` is the file name.
    case none
    /// This text.
    case text(OutgoingText)

    /// The caption as `own` sends it: its `m.mentions` never name `own`.
    package func sent(by own: UserId) -> AttachmentCaption {
        switch self {
        case .none: .none
        case .text(let text): .text(text.sent(by: own))
        }
    }
}
