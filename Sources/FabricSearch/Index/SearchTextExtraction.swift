internal import FabricCore
package import FabricJSON
internal import FabricProtocol
package import FabricRichText

package enum SearchDocumentKind: Sendable, Equatable {
    case message
    case serverNotice
}

/// The effective plain text of one readable message content (DC 14.2), through the one rich-text pipeline
/// every surface uses (`RichContent`, then `PlainProjection` with the `.searchIndex` purpose: spoiler and code
/// text included, mentions as name and ID, reply fallback stripped), plus `filename` for files, and the kind of
/// document the text makes (an `m.server_notice` message is recorded as one, so a query can hide it outside the
/// server-notices room, DC 14.2).
package enum SearchTextExtraction {
    /// The text of `content` of an event of `type`; nil content, a content its type's grammar refuses, and a
    /// projection with no visible character all have no text.
    package static func text(type: String, content: JSONView?, reply: ReplyRelation) -> ExtractedText {
        guard let content else {
            return .noText
        }
        let pieces: [String]
        var kind = SearchDocumentKind.message
        switch type {
        case "m.room.message":
            guard let message = try? RoomMessageContent(json: content) else {
                return .noText
            }
            pieces = messagePieces(message, reply: reply)
            if case .serverNotice = message.kind {
                kind = .serverNotice
            }
        case "m.sticker":
            guard let sticker = try? StickerContent(json: content) else {
                return .noText
            }
            pieces = [sticker.body]
        default:
            guard let poll = try? PollStartContent(json: content) else {
                return .noText
            }
            pieces = [poll.poll.question.plainText ?? ""] + poll.poll.answers.map { $0.text.plainText ?? "" }
        }
        let text = pieces.filter { !$0.allSatisfy(\.isWhitespace) }.joined(separator: "\n")
        return text.isEmpty ? .noText : .text(text, kind)
    }

    /// The projected text of a message, then its file name when it differs from the body.
    private static func messagePieces(_ message: RoomMessageContent, reply: ReplyRelation) -> [String] {
        let document = RichContent.document(body: UserText(message.body), formatted: formatted(of: message.kind), reply: reply)
        let projected = SearchTextAccess.characters(
            of: PlainProjection.text(of: document, for: .searchIndex, names: NoMentionNames()))
        switch message.kind {
        case .image(let media), .video(let media), .audio(let media), .file(let media):
            guard let filename = media.filename, filename != message.body else {
                return [projected]
            }
            return [projected, filename]
        case .text, .emote, .notice, .location, .serverNotice, .keyVerificationRequest, .unknown:
            return [projected]
        }
    }

    /// The formatted body or caption of the msgtypes that carry one, as `RichContent.document(for:)` reads it;
    /// the reply relation comes from the cleartext `m.relates_to`, which decrypted payloads no longer hold.
    private static func formatted(of kind: MessageKind) -> FormattedBody? {
        switch kind {
        case .text(let message), .emote(let message), .notice(let message): message.formatted
        case .image(let media), .video(let media), .audio(let media), .file(let media): media.caption
        case .keyVerificationRequest, .location, .serverNotice, .unknown: nil
        }
    }
}

/// The outcome of extracting an event's text.
package enum ExtractedText: Sendable, Equatable {
    /// Text to index, making a document of this kind.
    case text(String, SearchDocumentKind)
    /// Nothing to index: the event counts as unindexable.
    case noText
}
