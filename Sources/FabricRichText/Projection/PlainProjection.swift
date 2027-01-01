package import FabricCore

/// Plain text of a document for notifications, previews, accessibility, the search index, export and the outgoing
/// `body` (ES 1.7.5).
///
/// Every surface reads the same lines, rendered once from the document; purposes differ only by what the
/// table of ES 1.7.5 says: the words they insert for spoilers and structure, the markers export writes, and
/// the length rules of the one-line surfaces (RENDER-06). Truncation counts grapheme clusters, never bytes
/// or UTF-16 units (RENDER-08).
///
/// `projectText(of:for:names:)` is the `@concurrent` form for callers that may be on the main actor (BB 6.1,
/// ES 1.1): it always runs on the global concurrent executor, so a main-actor caller can only `await` it.
/// `text(of:for:names:)` runs on its caller's executor and is for callers already off the main actor that
/// must not suspend, such as commit-time builders and the search indexer inside a store transaction.
///
/// ```swift
/// let body = await PlainProjection.projectText(of: document, for: .notification(vocabulary), names: names)
/// let line = PlainProjection.text(of: document, for: .searchIndex, names: names)   // already off main
/// ```
package enum PlainProjection {
    /// The most grapheme clusters a notification body holds.
    package static let notificationLimit = 240
    /// The most grapheme clusters a preview holds.
    package static let previewLimit = 200

    /// Activity needs the same spoiler and fallback rules as a notification.
    /// Preserve list boundaries and the whole original search prefix. A
    /// late mention can add one more bounded passage to the local inbox.
    package static func activityText(
        of document: RichDocument, vocabulary: ProjectionVocabulary, names: some MentionNameLookup, near mention: String?
    ) -> UserText {
        let renderer = LineRenderer(purpose: .notification(vocabulary), names: names, maths: .source, marksLists: true)
        let pieces = nonEmpty(renderer.lines(of: document.blocks))
        var line = ""
        for piece in pieces {
            if let last = line.last {
                // A hard break without punctuation separates two thoughts.
                // A list marker supplies that separation itself.
                let list = piece.first == "•" || piece.drop(while: \.isNumber).hasPrefix(".\u{00a0}")
                line += list || last.isPunctuation ? " " : " · "
            }
            line += piece
        }
        let start = GraphemeTruncation.truncate(line, to: notificationLimit)
        guard let mention, start != line, !start.contains(mention), let match = line.firstRange(of: mention) else { return UserText(start) }
        let extended = GraphemeTruncation.truncate(line, to: 2 * notificationLimit)
        if extended.contains(mention) { return UserText(extended) }
        let context = line[..<match.lowerBound].suffix(notificationLimit / 3)
        let word = context.firstIndex(where: \.isWhitespace).map { line.index(after: $0) } ?? match.lowerBound
        let excerpt = GraphemeTruncation.truncate(String(line[word...].prefix(notificationLimit)), to: notificationLimit - 1)
        return UserText(start + " " + excerpt)
    }

    /// The authored words used for Activity's legacy mention and keyword decisions. Rich quote and code block content
    /// cannot address a person on behalf of the sender. Matrix reply fallbacks have already been stripped on parsing.
    package static func attentionText(of document: RichDocument) -> UserText {
        let renderer = LineRenderer(purpose: .searchIndex, names: NoMentionNames(), maths: .source, ignoresQuotedMaterial: true)
        return UserText(renderer.lines(of: document.blocks).joined(separator: "\n"))
    }

    /// The text of `document` for `purpose`, naming pills through `names`, every formula read as `maths` says (its
    /// LaTeX source unless the caller knows which formulas are drawn).
    package static func text(
        of document: RichDocument, for purpose: ProjectionPurpose, names: some MentionNameLookup, maths: ProjectedMaths = .source,
        collapsingDetails: Bool = false
    ) -> UserText {
        let renderer = LineRenderer(purpose: purpose, names: names, maths: maths, collapsingDetails: collapsingDetails)
        let lines = renderer.lines(of: document.blocks)
        let text: String =
            switch purpose {
            case .notification:
                GraphemeTruncation.truncate(oneLine(lines), to: notificationLimit)
            case .preview:
                GraphemeTruncation.truncate(nonEmpty(lines, limit: 2).joined(separator: " "), to: previewLimit)
            case .accessibility, .searchIndex, .searchResult, .export, .outgoingBody:
                lines.joined(separator: "\n")
            }
        return UserText(text)
    }

    /// `text(of:for:names:)` on the global concurrent executor, for callers that may be on the main actor
    /// (previews and accessibility text built for a view model). `names` is consulted on that executor, which
    /// is why `MentionNameLookup` is `Sendable`.
    @concurrent package static func projectText(
        of document: RichDocument, for purpose: ProjectionPurpose, names: some MentionNameLookup
    ) async -> UserText {
        text(of: document, for: purpose, names: names)
    }

    /// Text that arrived as plain text (a poll's question, the `body` of an event type Fabric does not read, a room's
    /// name) made a one-line surface's text (hostile-input B19): broken at every line break (U+000A to U+000D, U+0085,
    /// U+2028, U+2029), any other control character (a tab, NUL, ESC) a space, the non-empty lines joined by single
    /// spaces, and at most `limit` grapheme clusters.
    package static func line(of text: String, limit: Int) -> UserText {
        let kept = String(String.UnicodeScalarView(text.unicodeScalars.map { scalar -> Unicode.Scalar in
            if Character(scalar).isNewline {
                return "\n"
            }
            return scalar.properties.generalCategory == .control ? " " : scalar
        }))
        return UserText(GraphemeTruncation.truncate(oneLine(kept.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)), to: limit))
    }

    /// `line(of:limit:)` of user text.
    package static func line(of text: UserText, limit: Int) -> UserText {
        line(of: text.revealForDisplay(), limit: limit)
    }

    /// The non-empty lines, each trimmed, joined by single spaces.
    static func oneLine(_ lines: [String]) -> String {
        nonEmpty(lines).joined(separator: " ")
    }

    /// The lines with their surrounding whitespace removed, empty ones dropped.
    static func nonEmpty(_ lines: [String], limit: Int = .max) -> [String] {
        var kept: [String] = []
        for line in lines {
            if kept.count >= limit { break }
            guard let start = line.firstIndex(where: { !$0.isWhitespace }),
                let last = line.lastIndex(where: { !$0.isWhitespace })
            else { continue }
            if start == line.startIndex, line.index(after: last) == line.endIndex {
                kept.append(line)
            } else {
                kept.append(String(line[start...last]))
            }
        }
        return kept
    }
}

/// Renders blocks into lines for one purpose.
private struct LineRenderer<Names: MentionNameLookup> {
    let purpose: ProjectionPurpose
    /// The name lookup.
    let names: Names
    /// How formulas read.
    let maths: ProjectedMaths
    /// Activity's legacy attention rules consider only authored prose.
    var ignoresQuotedMaterial = false
    var marksLists = false
    var collapsingDetails = false

    /// The lines of `blocks`; export separates blocks with a blank line.
    func lines(of blocks: [RichBlock]) -> [String] {
        if blocks.count == 1 { return lines(of: blocks[0]) }
        return blocks.enumerated().flatMap { index, block -> [String] in
            let separator: [String]
            if case .export = purpose, index > 0 { separator = [""] } else { separator = [] }
            return separator + lines(of: block)
        }
    }

    /// The lines of one block.
    private func lines(of block: RichBlock) -> [String] {
        switch block {
        case .paragraph(let content), .heading(_, let content):
            return split(text(of: content))
        case .quote(let blocks):
            if ignoresQuotedMaterial { return [] }
            let inner = lines(of: blocks)
            return switch purpose {
            case .export, .outgoingBody: inner.map { $0.isEmpty ? ">" : "> " + $0 }
            case .accessibility(let words): [words.quote] + inner
            case .notification, .preview, .searchIndex, .searchResult: inner
            }
        case .codeBlock(let language, let code):
            if ignoresQuotedMaterial { return [] }
            let codeLines = split(code.revealForDisplay())
            return switch purpose {
            case .export, .outgoingBody: ["```" + Self.fenceLabel(language)] + codeLines + ["```"]
            case .accessibility(let words): [words.codeBlock] + codeLines
            case .notification, .preview, .searchIndex, .searchResult: codeLines
            }
        case .list(let style, let items):
            return items.enumerated().flatMap { offset, item in listItem(item, style: style, offset: offset) }
        case .table(let table):
            let caption: [String] =
                switch table.caption {
                case .absent: []
                case .present(let content): split(text(of: content))
                }
            return caption + (table.header + table.body).map { row in
                row.cells.map { PlainProjection.oneLine(lines(of: $0.content)) }.joined(separator: "\t")
            }
        case .details(let summary, let body):
            return split(text(of: summary)) + (collapsingDetails ? [] : lines(of: body))
        case .rule:
            return purpose.writesStructure ? ["---"] : []
        case .maths(let source, let fallback):
            guard case .asDrawn(let typesetter) = maths, !typesetter.typesets(source) else {
                return split(source.revealForDisplay())
            }
            return switch MathsDisplay.of(source: source, fallback: fallback) {
            case .fallback(let blocks): lines(of: blocks)
            case .source(let text): split(text.revealForDisplay())
            }
        }
    }

    /// The lines of one list item.
    private func listItem(_ item: [RichBlock], style: ListStyle, offset: Int) -> [String] {
        var inner = lines(of: item)
        switch purpose {
        case .export, .outgoingBody:
            let marker =
                switch style {
                case .bulleted: "- "
                case .numbered(let start): "\(start.number(at: offset)). "
                }
            let indent = String(repeating: " ", count: marker.count)
            return inner.enumerated().map { index, line in
                index == 0 ? marker + line : line.isEmpty ? line : indent + line
            }.ifEmpty([String(marker.dropLast())])
        case .accessibility, .notification, .preview:
            // Numbering can carry the answer itself, even in a one-item list.
            // Keep it out of the stored search terms and their highlight offsets.
            if let first = inner.firstIndex(where: { !$0.isEmpty }) {
                switch style {
                case .numbered(let start): inner[first] = start.displayMarker(at: offset) + inner[first]
                case .bulleted where marksLists: inner[first] = "•\u{00a0}" + inner[first]
                case .bulleted: break
                }
            }
            if case .accessibility(let words) = purpose { return [words.listItem] + inner }
            return inner
        case .searchIndex, .searchResult:
            return inner
        }
    }

    private func text(of inlines: [RichInline]) -> String {
        if inlines.count == 1 { return text(of: inlines[0]) }
        return inlines.map(text(of:)).joined()
    }

    /// The text of one inline.
    private func text(of inline: RichInline) -> String {
        switch inline {
        case .text(let text):
            return text.revealForDisplay()
        case .styled(_, let children), .colored(_, let children):
            return text(of: children)
        case .link(let target, let children):
            let visible = text(of: children)
            // A Matrix permalink can parse as a mention rather than a web link.
            // Its exact address already discloses the destination in the plain body.
            if purpose.writesStructure, visible.utf8.elementsEqual(target.url.rawValue.utf8) { return visible }
            if purpose.isOutgoingBody, target.url.scheme == .mailto, target.url.rawValue == "mailto:" + visible { return visible }
            guard purpose.writesStructure, target.disclosure.differs || LinkScanner.wholeTextLink(visible) == nil
            else {
                return visible
            }
            return visible.isEmpty ? target.url.rawValue : "\(visible) (\(target.url.rawValue))"
        case .mention(let target, let children, _):
            let visible = text(of: children)
            // The row draws the sender's words, then the message's pill: the label reads both (owner's decision,
            // 2026-11-18), and the notification and the preview, which are the label's lines shortened, read the same.
            // A lookup that knows no name for the message (no window's names) reads the words alone.
            guard purpose.readsAsDrawn, MentionShape.of(target, words: MentionShape.words(of: children)) == .wordsAndPill else {
                return mention(target, visible: visible)
            }
            guard case .known(let pill) = names.name(for: target) else {
                return visible
            }
            return "\(visible), \(pill.revealForDisplay())"
        case .spoiler(let reason, let children):
            return switch purpose {
            case .notification(let words), .preview(let words): words.spoiler
            case .accessibility(let words):
                switch words.spoilers {
                case .hidden: words.hiddenSpoiler
                case .revealed: words.spoiler + ", " + text(of: children)
                }
            case .searchIndex, .searchResult, .export: text(of: children)
            case .outgoingBody: SpoilerFallback.text(for: reason)
            }
        case .inlineImage(_, _, .customEmote(.some(let title))) where purpose.isOutgoingBody:
            // A client without image packs reads the body: the shortcode between colons, as typed (DESIGN.md C57).
            return ":\(title.revealForDisplay()):"
        case .inlineImage(_, let alt, _):
            return alt.revealForDisplay()
        case .maths(let source, let fallback):
            guard case .asDrawn(let typesetter) = maths, !typesetter.typesets(source) else {
                return source.revealForDisplay()
            }
            return switch MathsDisplay.of(source: source, fallback: fallback) {
            case .fallback(let inlines): text(of: inlines)
            case .source(let text): text.revealForDisplay()
            }
        case .lineBreak:
            return "\n"
        }
    }

    /// A pill as text: the display name when known. Else, where a person reads it (a notification, a preview, a
    /// VoiceOver label, a search result), what the drawn pill reads: the identifier, never the text the sender wrapped
    /// the link in (DESIGN.md "Pills"); the search index, an export and an outgoing body keep the link text, the index
    /// with the identifier after it, as after a known name.
    private func mention(_ target: MentionTarget, visible: String) -> String {
        let identifier = Self.identifier(of: target)
        let fallback = visible.isEmpty ? identifier : visible
        guard case .known(let name) = names.name(for: target) else {
            if case .event = target, case .preview(let words) = purpose, let label = words.messageLink { return label }
            switch purpose {
            case .notification, .preview, .accessibility, .searchResult:
                return identifier
            case .searchIndex:
                return fallback != identifier ? "\(fallback) \(identifier)" : fallback
            case .export, .outgoingBody:
                return fallback
            }
        }
        let displayName = name.revealForDisplay()
        return purpose == .searchIndex ? "\(displayName) \(identifier)" : displayName
    }

    private static func identifier(of target: MentionTarget) -> String {
        switch target {
        case .user(let user): user.rawValue
        case .room(let room, _): room.rawValue
        case .event(let room, let event, _): "\(room.rawValue)/\(event.rawValue)"
        case .roomNotification: MentionTarget.roomNotificationText
        }
    }

    /// The language after the opening fence of an exported code block.
    private static func fenceLabel(_ language: CodeLanguage) -> String {
        switch language {
        case .unspecified: ""
        case .named(let name): name.rawValue
        }
    }

    /// `text` split at newlines.
    private func split(_ text: String) -> [String] {
        if !text.utf8.contains(UInt8(ascii: "\n")) { return [text] }
        return text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }
}

/// A fallback for empty collections.
extension Array {
    /// The array, or `fallback` when it is empty.
    fileprivate func ifEmpty(_ fallback: [Element]) -> [Element] {
        isEmpty ? fallback : self
    }
}
