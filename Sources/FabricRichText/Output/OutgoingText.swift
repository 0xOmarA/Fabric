package import FabricCore
package import FabricProtocol

/// The `body`, formatted body and `m.mentions` of an outgoing message, built from the composer's document
/// (ES 1.7.6, C98).
///
/// Plain messages carry the editor's text. A formatted message carries two representations of the same draft.
/// Its plain body preserves authored lines, with quote and list markers, link destinations and spoiler
/// placeholders. Its HTML uses paragraph and list boundaries for the recipient's layout. The serializer
/// reads that HTML back before sending it. If it changes the visible text, only the plain fallback is sent.
/// `m.mentions` always lists the pills' users and `room: true` for an `@room` pill, so receivers never fall
/// back to matching the body. Fabric never sends reply fallbacks.
///
/// ```swift
/// let outgoing = OutgoingText(draft: composerDocument, names: memberNames)
/// let content = outgoing.messageContent(.text)
/// ```
package struct OutgoingText: Sendable, Hashable {
    /// The plain-text `body`.
    package let body: String
    /// Whether the message carries HTML, and why not when it does not.
    package let format: OutgoingFormat
    /// The `m.mentions` object.
    package let mentions: MentionsContent

    /// The outgoing text of the composer's `draft`, naming pills through `names`.
    package init(draft composed: RichDocument, names: some MentionNameLookup) {
        let draft = RichDocument(blocks: Self.withoutEmptyQuoteEnds(composed.blocks))
        let found = MentionExtractor.mentions(in: draft)
        mentions = MentionsContent(
            userIds: found.users.isEmpty ? nil : found.users, room: found.room == .present ? true : nil)
        let visible = VisibleText.of(draft)
        guard Self.hasFormatting(draft) else {
            body = visible
            format = .plain(.noFormatting)
            return
        }
        let authored = ComposerTypingRules.linkingMailAddresses(in: RichDocument(blocks: Self.linkified(draft.blocks)))
        let linked = MessageParagraphs.forDisplay(authored)
        let html = HTMLSerializer.html(linked)
        let reparsed = RichContent.document(html: html)
        body = PlainProjection.text(of: authored, for: .outgoingBody, names: names).revealForDisplay()
        guard Self.sameVisibleText(VisibleText.of(reparsed), VisibleText.of(linked)) else {
            format = .plain(.htmlWouldDiffer)
            return
        }
        format = .html(FormattedBody(format: .customHTML, body: html))
    }

    /// Keeps another client's editable Markdown when it still encodes exactly this message.
    /// Checks both bodies and mentions after parsing, so stale or unrelated fallback text cannot be sent.
    package func preservingMarkdown(from previous: UserText?, names: some MentionNameLookup) -> OutgoingText {
        guard let previous, case .html = format else { return self }
        let raw = previous.revealForDisplay()
        guard raw != body, raw.utf8.count <= 65_536 else { return self }
        let settings = ShortcutSettings(formatAsYouType: .enabled, headings: .enabled)
        func decoded(_ source: String) -> OutgoingText {
            OutgoingText(draft: MarkdownShortcuts.document(typing: source, settings: settings), names: names)
        }
        let baseline = decoded(raw)
        guard baseline.body != raw,
            let updated = MarkdownBodyCorrection.update(raw, from: baseline.body, to: body),
            decoded(updated) == self else { return self }
        return OutgoingText(body: updated, format: format, mentions: mentions)
    }

    /// The text of a message the account's own user `own` sends: the same body and format, with `own` left out of
    /// `m.mentions.user_ids` (`mentions.md` 34 to 36: outgoing messages cannot self-notify), and `user_ids` absent when
    /// nobody else remains. The pill stays in the body and the HTML.
    package func sent(by own: UserId) -> OutgoingText {
        let others = (mentions.userIds ?? []).filter { $0 != own }
        return OutgoingText(
            body: body, format: format,
            mentions: MentionsContent(userIds: others.isEmpty ? nil : others, room: mentions.room, extensions: mentions.extensions))
    }

    /// A text from its parts.
    private init(body: String, format: OutgoingFormat, mentions: MentionsContent) {
        self.body = body
        self.format = format
        self.mentions = mentions
    }

    /// An `m.room.message` content of `msgtype` carrying this text.
    package func messageContent(_ msgtype: TextMsgtype) -> RoomMessageContent {
        let message = TextMessage(formatted: format.formattedBody)
        let kind: MessageKind =
            switch msgtype {
            case .text: .text(message)
            case .emote: .emote(message)
            case .notice: .notice(message)
            }
        return RoomMessageContent(body: body, kind: kind, mentions: mentions)
    }

    /// Whether the composer applied any formatting: a block other than a paragraph, or an inline other than
    /// text and line breaks.
    private static func hasFormatting(_ document: RichDocument) -> Bool {
        document.blocks.contains { block in
            guard case .paragraph(let content) = block else {
                return true
            }
            return content.contains { inline in
                switch inline {
                case .text, .lineBreak: false
                case .styled, .link, .mention, .colored, .spoiler, .inlineImage, .maths: true
                }
            }
        }
    }

    /// Whether two visible texts are equal once no-break spaces and tabs count as spaces: the serialiser keeps spaces
    /// HTML would collapse as no-break spaces, and a tab outside code is drawn by HTML as one space (owner-1123-B: a
    /// pasted tab no longer costs a message its formatting; the plain `body` keeps the tab).
    private static func sameVisibleText(_ parsed: String, _ composed: String) -> Bool {
        let spaced = { (text: String) in text.unicodeScalars.map { $0 == "\u{00A0}" || $0 == "\t" ? " " : $0 } }
        return spaced(parsed) == spaced(composed)
    }

    /// Blocks whose quotes end at their last nonempty line, as Slack drops a quote's empty last line; the body keeps
    /// it as the blank line after the quote.
    private static func withoutEmptyQuoteEnds(_ blocks: [RichBlock]) -> [RichBlock] {
        var out: [RichBlock] = []
        for (index, block) in blocks.enumerated() {
            guard case .quote(var inner) = block else {
                out.append(block)
                continue
            }
            var trimmed = false
            while let last = inner.last, case .paragraph(var content) = last {
                while content.last == .lineBreak {
                    content.removeLast()
                    trimmed = true
                }
                guard content.isEmpty, inner.count > 1 else {
                    inner[inner.count - 1] = .paragraph(content)
                    break
                }
                inner.removeLast()
                trimmed = true
            }
            out.append(.quote(inner))
            if trimmed, index + 1 < blocks.count, blocks[index + 1] != .paragraph([]) {
                out.append(.paragraph([]))
            }
        }
        return out
    }

    /// Blocks with links and mentions detected in their text.
    private static func linkified(_ blocks: [RichBlock]) -> [RichBlock] {
        blocks.map { block in
            switch block {
            case .paragraph(let content): .paragraph(InlineNormalizer.linkified(content))
            case .heading(let level, let content): .heading(level, InlineNormalizer.linkified(content))
            case .quote(let blocks): .quote(linkified(blocks))
            case .list(let style, let items): .list(style, items: items.map(linkified))
            case .details(let summary, let body):
                .details(summary: InlineNormalizer.linkified(summary), body: linkified(body))
            case .table(let table):
                .table(
                    RichTable(
                        caption: table.caption, header: table.header.map(linkified), body: table.body.map(linkified)))
            case .codeBlock, .rule, .maths: block
            }
        }
    }

    /// A table row with links detected in its cells.
    private static func linkified(_ row: RichTableRow) -> RichTableRow {
        RichTableRow(cells: row.cells.map { RichTableCell(role: $0.role, content: linkified($0.content)) })
    }
}

/// Whether an outgoing message carries HTML.
package enum OutgoingFormat: Sendable, Hashable {
    /// `format` and `formatted_body`.
    case html(FormattedBody)
    /// Plain text only.
    case plain(PlainTextReason)

    /// The formatted body, when the message has one.
    package var formattedBody: FormattedBody? {
        switch self {
        case .html(let formatted): formatted
        case .plain: nil
        }
    }
}

/// Why an outgoing message is plain text.
package enum PlainTextReason: Sendable, Hashable {
    /// The composer applied no formatting.
    case noFormatting
    /// The HTML would not show the composer's visible text, so the text is sent exactly as shown (C98).
    case htmlWouldDiffer
}

/// The msgtypes the composer sends text as.
package enum TextMsgtype: Sendable, Hashable {
    /// `m.text`.
    case text
    /// `m.emote` (`/me`).
    case emote
    /// `m.notice`.
    case notice
}
