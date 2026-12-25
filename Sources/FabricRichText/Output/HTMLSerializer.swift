internal import FabricCore
internal import FabricProtocol

/// Writes a document as the allowlisted HTML subset for outgoing messages and edits (ES 1.7.6).
///
/// A container holding a single paragraph writes its content without `p` (so a one-paragraph message has no
/// wrapping `p`), line breaks are `br`, pills are matrix.to links (`@room` is its text), colours are
/// `data-mx-color` spans, and only `#rrggbb` colours, allowlisted link schemes and `mxc://` images can occur
/// because the document cannot hold anything else. Parsing the output gives back the same document for every
/// document the parser produces (the round-trip property of RENDER-04), except that an image size declared
/// invalid has no valid value to write and comes back absent. Text whose spaces HTML would collapse
/// (a run of spaces, a space at the start or end of a line) is written with no-break spaces, so other clients
/// show it; a tab is written as itself where HTML keeps one space for it, and as a no-break space where HTML would
/// drop it; the send-time check of `OutgoingText` catches whatever still differs.
///
/// ```swift
/// HTMLSerializer.html(RichContent.document(html: "<b>a</b>"))   // "<strong>a</strong>"
/// ```
package enum HTMLSerializer {
    package static func html(_ document: RichDocument) -> String {
        write(document, forDraft: false)
    }

    /// Reuse the same markup for local drafts, keeping tabs even at a line boundary.
    package static func draft(_ document: RichDocument) -> String {
        write(document, forDraft: true)
    }

    private static func write(_ document: RichDocument, forDraft: Bool) -> String {
        var writer = HTMLWriter(forDraft: forDraft)
        writer.writeContainer(document.blocks)
        return writer.output
    }
}

/// The output and whitespace state of one serialisation.
private struct HTMLWriter {
    let forDraft: Bool
    /// The HTML written so far.
    var output = ""
    /// Whether the last character written starts a line or is a space, so a following space would collapse.
    private var position = LinePosition.lineStart

    init(forDraft: Bool) {
        self.forDraft = forDraft
    }

    /// Where the writer stands with respect to collapsible whitespace.
    private enum LinePosition {
        /// At the start of a line or after a space.
        case lineStart
        /// After visible content.
        case content
    }

    /// Whether the content being written is the last on its line.
    private enum LineEnd {
        /// More content follows on the same line.
        case continues
        /// A line break or the end of the block follows.
        case ends
    }

    /// Writes a list of blocks; a lone paragraph is written without `p`.
    mutating func writeContainer(_ blocks: [RichBlock]) {
        position = .lineStart
        if blocks.count == 1, case .paragraph(let content) = blocks.first, !content.isEmpty {
            writeParagraph(content)
            return
        }
        for block in blocks {
            write(block)
        }
    }

    /// Writes one block.
    private mutating func write(_ block: RichBlock) {
        position = .lineStart
        switch block {
        case .paragraph(let content):
            output += "<p>"
            writeParagraph(content)
            output += "</p>"
        case .heading(let level, let content):
            output += "<\(level.tagName)>"
            writeParagraph(content)
            output += "</\(level.tagName)>"
        case .quote(let blocks):
            output += "<blockquote>"
            writeContainer(blocks)
            output += "</blockquote>"
        case .codeBlock(let language, let code):
            writeCode(code.revealForDisplay(), language: language)
        case .list(let style, let items):
            let tag: String
            switch style {
            case .bulleted:
                tag = "ul"
                output += "<ul>"
            case .numbered(let start):
                tag = "ol"
                output += start == .one ? "<ol>" : "<ol start=\"\(start.value)\">"
            }
            for item in items {
                output += "<li>"
                writeContainer(item)
                output += "</li>"
            }
            output += "</\(tag)>"
        case .table(let table):
            writeTable(table)
        case .details(let summary, let body):
            output += "<details><summary>"
            writeParagraph(summary)
            output += "</summary>"
            writeContainer(body)
            output += "</details>"
        case .rule:
            output += "<hr>"
        case .maths(let source, let fallback):
            output += "<div data-mx-maths=\"\(Self.escapedAttribute(source.revealForDisplay()))\">"
            writeContainer(fallback)
            output += "</div>"
        }
        position = .lineStart
    }

    /// Writes a code block; a leading newline is doubled and a trailing one repeated, because HTML drops the
    /// newline after `<pre>` and the parser drops one before `</pre>`.
    private mutating func writeCode(_ code: String, language: CodeLanguage) {
        switch language {
        case .unspecified: output += "<pre><code>"
        case .named(let name): output += "<pre><code class=\"language-\(name.rawValue)\">"
        }
        if code.hasPrefix("\n") {
            output += "\n"
        }
        output += Self.escapedText(code)
        if code.hasSuffix("\n") {
            output += "\n"
        }
        output += "</code></pre>"
    }

    /// Writes a table with its caption and its header and body sections.
    private mutating func writeTable(_ table: RichTable) {
        output += "<table>"
        if case .present(let caption) = table.caption {
            output += "<caption>"
            position = .lineStart
            writeParagraph(caption)
            output += "</caption>"
        }
        for (tag, rows) in [("thead", table.header), ("tbody", table.body)] where !rows.isEmpty {
            output += "<\(tag)>"
            for row in rows {
                output += "<tr>"
                for cell in row.cells {
                    let cellTag = cell.role == .header ? "th" : "td"
                    output += "<\(cellTag)>"
                    writeContainer(cell.content)
                    output += "</\(cellTag)>"
                }
                output += "</tr>"
            }
            output += "</\(tag)>"
        }
        output += "</table>"
    }

    /// A browser needs a terminal br to paint an empty last line. It carries no extra
    /// newline in the document. A paragraph containing just that br is an explicit empty line.
    private mutating func writeParagraph(_ inlines: [RichInline]) {
        writeInlines(inlines, lineEnd: .ends)
        if inlines.isEmpty || inlines.last?.endsInLineBreak == true {
            output += "<br>"
        }
    }

    /// Writes inline content; `lineEnd` says whether the content's end is the end of a line.
    private mutating func writeInlines(_ inlines: [RichInline], lineEnd: LineEnd) {
        for (index, inline) in inlines.enumerated() {
            let next = inlines.index(after: index)
            let end: LineEnd =
                next == inlines.endIndex
                ? lineEnd : inlines[next] == .lineBreak ? .ends : .continues
            write(inline, lineEnd: end)
        }
    }

    /// Writes one inline.
    private mutating func write(_ inline: RichInline, lineEnd: LineEnd) {
        switch inline {
        case .text(let text):
            writeText(text.revealForDisplay(), lineEnd: lineEnd)
        case .styled(let style, let children):
            output += "<\(style.tagName)>"
            writeInlines(children, lineEnd: lineEnd)
            output += "</\(style.tagName)>"
        case .link(let target, let children):
            output += "<a href=\"\(Self.escapedAttribute(target.url.rawValue))\">"
            writeInlines(children, lineEnd: lineEnd)
            output += "</a>"
        case .mention(let target, let children, let action):
            guard let url = action.flatMap({ MatrixLink(target: target, action: $0).matrixURI }) ?? target.matrixToURL else {
                writeInlines(children.isEmpty ? [.text(MentionTarget.roomNotificationText)] : children, lineEnd: lineEnd)
                return
            }
            output += "<a href=\"\(Self.escapedAttribute(url))\">"
            writeInlines(children, lineEnd: lineEnd)
            output += "</a>"
            position = .content
        case .colored(let colors, let children):
            let foreground = colors.foregroundColor.map { " data-mx-color=\"\($0.hexString)\"" } ?? ""
            let background = colors.backgroundColor.map { " data-mx-bg-color=\"\($0.hexString)\"" } ?? ""
            output += "<span\(foreground)\(background)>"
            writeInlines(children, lineEnd: lineEnd)
            output += "</span>"
        case .spoiler(let reason, let children):
            switch reason {
            case .unstated: output += "<span data-mx-spoiler>"
            case .stated(let text): output += "<span data-mx-spoiler=\"\(Self.escapedAttribute(text.revealForDisplay()))\">"
            }
            writeInlines(children, lineEnd: lineEnd)
            output += "</span>"
        case .inlineImage(let source, let alt, .picture(let size)):
            let dimensions: String =
                switch size {
                case .valid(let pixels): " width=\"\(pixels.width)\" height=\"\(pixels.height)\""
                case .invalid, .absent: ""
                }
            output += "<img src=\"\(Self.escapedAttribute(source.rawValue))\" alt=\"\(Self.escapedAttribute(alt.revealForDisplay()))\"\(dimensions)>"
            position = .content
        case .inlineImage(let source, let alt, .customEmote(let title)):
            let titled = title.map { " title=\"\(Self.escapedAttribute($0.revealForDisplay()))\"" } ?? ""
            output +=
                "<img data-mx-emoticon src=\"\(Self.escapedAttribute(source.rawValue))\" alt=\"\(Self.escapedAttribute(alt.revealForDisplay()))\"\(titled) height=\"\(Self.emoteHeight)\">"
            position = .content
        case .maths(let source, let fallback):
            output += "<span data-mx-maths=\"\(Self.escapedAttribute(source.revealForDisplay()))\">"
            writeInlines(fallback, lineEnd: lineEnd)
            output += "</span>"
            position = .content
        case .lineBreak:
            output += "<br>"
            position = .lineStart
        }
    }

    /// Writes text: markup characters escaped, a newline as `br`, and a space that HTML would collapse (after
    /// a space, at a line start, or ending a line) as a no-break space.
    private mutating func writeText(_ text: String, lineEnd: LineEnd) {
        let scalars = Array(text.unicodeScalars)
        var written = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            let isLast = index == scalars.count - 1
            switch scalar {
            case "\n":
                output += String(written) + "<br>"
                written = String.UnicodeScalarView()
                position = .lineStart
            case " ", "\t", "\r", "\u{0C}":
                let endsLine = (isLast && lineEnd == .ends) || (!isLast && scalars[index + 1] == "\n")
                if position == .lineStart || endsLine {
                    written.append(contentsOf: (forDraft && scalar == "\t" ? "&Tab;" : "&nbsp;").unicodeScalars)
                    position = .content
                } else {
                    // A tab stays a tab, so `<code>` and every client that keeps whitespace get it as typed; HTML draws it
                    // as the one space the send-time check counts it as (`OutgoingText`).
                    written.append(scalar == "\t" ? "\t" : " ")
                    position = .lineStart
                }
            case "&":
                written.append(contentsOf: "&amp;".unicodeScalars)
                position = .content
            case "<":
                written.append(contentsOf: "&lt;".unicodeScalars)
                position = .content
            case ">":
                written.append(contentsOf: "&gt;".unicodeScalars)
                position = .content
            default:
                written.append(scalar)
                position = .content
            }
        }
        output += String(written)
    }

    /// Text with `&`, `<` and `>` escaped, and CR written as a reference, because a literal CR would read
    /// back as LF.
    static func escapedText(_ text: String) -> String {
        var escaped = ""
        escaped.reserveCapacity(text.utf8.count)
        for character in text {
            switch character {
            case "&": escaped += "&amp;"
            case "<": escaped += "&lt;"
            case ">": escaped += "&gt;"
            case "\r": escaped += "&#13;"
            case "\r\n": escaped += "&#13;\n"
            default: escaped.append(character)
            }
        }
        return escaped
    }

    /// The `height` every custom emote is sent with: the specification requires the attribute, for clients without
    /// emote support, and recommends 32; no `width`, so the image keeps its aspect ratio (`image_packs.md`).
    static let emoteHeight = 32

    /// An attribute value for double quotes, with `&`, `"`, `<` and `>` escaped.
    static func escapedAttribute(_ text: String) -> String {
        escapedText(text).replacing("\"", with: "&quot;")
    }
}
