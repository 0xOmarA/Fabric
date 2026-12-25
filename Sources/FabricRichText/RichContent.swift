package import FabricCore
package import FabricProtocol

/// The one content pipeline from message fields to a `RichDocument` (ES 1.7.1).
///
/// A reply first loses its fallback (`ReplyFallback`); a formatted body in `org.matrix.custom.html` goes
/// through `HTMLTokenizer`, `TreeBuilder` and `Sanitizer`; anything else uses `body` through
/// `PlainBodyParser`. A formatted body that sanitises to nothing (only scripts, only an external image without
/// `alt`) falls back to `body`, so a message never renders empty while its body has text. Every function is
/// total and pure: any input yields a document (C97).
///
/// Each entry point comes in two forms. The `parseDocument` forms are `@concurrent` and `async` (BB 6.1,
/// ES 1.1): they always run on the global concurrent executor, so a main-actor caller can only `await` them
/// and the main actor never parses HTML (BB 6.2). Under `NonisolatedNonsendingByDefault` a synchronous
/// function runs on its caller's executor, so the synchronous `document` forms are for callers that are
/// already off the main actor and must not suspend: commit-time builders inside a store transaction, the
/// benchmark harness, and the forms' own `parseDocument` wrappers.
///
/// ```swift
/// let document = await RichContent.parseDocument(for: message)   // any isolation, never on main
/// let inside = RichContent.document(for: message)                 // already off main, no suspension
/// ```
package enum RichContent {
    /// The document of an `m.room.message`: its formatted body or caption when it has one, its body
    /// otherwise, with the reply fallback stripped when the message is a reply.
    package static func document(for message: RoomMessageContent, parsingHTML parse: (String) -> RichDocument = RichContent.document(html:)) -> RichDocument {
        let reply: ReplyRelation = message.relatesTo?.inReplyTo == nil ? .standalone : .reply
        return document(body: UserText(message.body), formatted: formattedBody(of: message.kind), reply: reply, parsingHTML: parse)
    }

    /// The document of a body and an optional formatted body.
    package static func document(
        body: UserText, formatted: FormattedBody?, reply: ReplyRelation, parsingHTML parse: (String) -> RichDocument = RichContent.document(html:)
    ) -> RichDocument {
        let plain = {
            let text = body.revealForDisplay()
            return switch reply {
            case .reply: PlainBodyParser.document(from: ReplyFallback.strip(body: text))
            case .standalone: PlainBodyParser.document(from: text)
            }
        }
        guard let formatted, case .customHTML = formatted.format else {
            return plain()
        }
        let document = parse(formatted.body)
        return document.blocks.allSatisfy { $0 == .paragraph([]) } ? plain() : document
    }

    /// The document of HTML: a formatted body, or HTML from the pasteboard (ES 1.7.7).
    package static func document(html: String) -> RichDocument {
        let interval = Signposts.begin(.richtextParse)
        defer { interval.end() }
        return Sanitizer.document(from: TreeBuilder.build(html))
    }

    /// Only Fabric's local draft writer uses the named entity for a collapsible space.
    /// Authored no-break spaces are literal and a typed ampersand is always escaped.
    package static func draft(html: String) -> RichDocument {
        Sanitizer.document(from: TreeBuilder.build(html.replacing("&nbsp;", with: " ")), as: .draft)
    }

    /// The document of a plain body, read literally.
    package static func document(plainBody: String) -> RichDocument {
        PlainBodyParser.document(from: plainBody)
    }

    /// `document(for:)` on the global concurrent executor, for callers that may be on the main actor
    /// (timeline, thread and search item builders, previews).
    @concurrent package static func parseDocument(for message: RoomMessageContent) async -> RichDocument {
        document(for: message)
    }

    /// `document(body:formatted:reply:)` on the global concurrent executor, for callers that may be on the
    /// main actor.
    @concurrent package static func parseDocument(
        body: UserText, formatted: FormattedBody?, reply: ReplyRelation
    ) async -> RichDocument {
        document(body: body, formatted: formatted, reply: reply)
    }

    /// `document(html:)` on the global concurrent executor: formatted bodies, and HTML pasted into the composer
    /// (ES 1.7.7), whose paste handler runs on the main actor and so must not parse in place.
    @concurrent package static func parseDocument(html: String) async -> RichDocument {
        document(html: html)
    }

    /// `document(plainBody:)` on the global concurrent executor, for callers that may be on the main actor;
    /// link scanning a long body is CPU work the main actor never runs.
    @concurrent package static func parseDocument(plainBody: String) async -> RichDocument {
        document(plainBody: plainBody)
    }

    /// The formatted body of the msgtypes whose model carries one (spec v1.10: text, emote, notice and the
    /// media captions). An in-room verification request is shown from its body: its model keeps no formatted
    /// body.
    private static func formattedBody(of kind: MessageKind) -> FormattedBody? {
        switch kind {
        case .text(let message), .emote(let message), .notice(let message): message.formatted
        case .image(let media), .video(let media), .audio(let media), .file(let media): media.caption
        case .keyVerificationRequest, .location, .serverNotice, .unknown: nil
        }
    }
}
