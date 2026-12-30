internal import AppKit
internal import FabricCore
internal import FabricRichText
internal import FabricUI

/// A short, styled excerpt for Sent. Keep the message's lines, including a
/// schedule after its heading or the steps in a list. Code stays in chips
/// and folded details and spoilers remain closed.
@MainActor
enum SentPreviewLine {
    static let lineLimit = 4

    /// The row text of `document`, its pills named by `names`, in `font` and `colour`.
    static func text(of document: RichDocument, names: any MentionNameLookup, font: NSFont, colour: NSColor) -> NSAttributedString {
        var writer = Writer(names: names, font: font, colour: colour)
        writer.write(document.blocks)
        return writer.output
    }

    /// The attribute naming the code a chip shows, on the chip's attachment character.
    static let codeKey = NSAttributedString.Key("fabric.sent-code")

    /// The plain words of `line`, each code chip by its code.
    static func plain(_ line: NSAttributedString) -> String {
        var words = ""
        unsafe line.enumerateAttribute(codeKey, in: NSRange(location: 0, length: line.length)) { value, range, _ in
            words += (value as? String) ?? (line.string as NSString).substring(with: range)
        }
        return words
    }

    /// Slack's inline code chip as one attachment (`c-mrkdwn__code`): the code in its mono font and colour on its fill,
    /// a 1 pt edge with 3 pt corners, 3 pt of padding inside the edge at each side, centred on the row's line, the code
    /// kept under `codeKey`.
    static func chip(_ code: String, rowFont font: NSFont, attributes: [NSAttributedString.Key: Any]) -> NSAttributedString {
        let mono = FabricFont.font(.inlineCode)
        let words = NSAttributedString(string: code, attributes: [.font: mono, .foregroundColor: FabricColor.color(.inlineCodeText)])
        let height: CGFloat = 21
        let size = CGSize(width: ceil(words.size().width) + 8, height: height)
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: size, flipped: true) { rect in
            let box = NSBezierPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), xRadius: 3, yRadius: 3)
            FabricColor.color(.inlineCodeFill).setFill()
            box.fill()
            FabricColor.color(.inlineCodeEdge).setStroke()
            box.lineWidth = 1
            box.stroke()
            words.draw(at: CGPoint(x: 4, y: (height - (mono.ascender - mono.descender)) / 2 + 0.5))
            return true
        }
        attachment.bounds = CGRect(x: 0, y: font.descender - (height - (font.ascender - font.descender)) / 2, width: size.width, height: height)
        let chip = NSMutableAttributedString(attachment: attachment)
        let whole = NSRange(location: 0, length: chip.length)
        chip.addAttributes(attributes, range: whole)
        chip.addAttribute(codeKey, value: code, range: whole)
        return chip
    }

    /// The looks an inline carries from the styles around it.
    private struct Style {
        var bold = false
        var italic = false
        /// Struck through.
        var struck = false
        var underlined = false
        /// Inline code.
        var code = false
    }

    /// Keep enough of a short message to read without opening the conversation.
    /// Only add a break if there are more words. A blank paragraph costs no space.
    private struct Writer {
        let names: any MentionNameLookup
        let font: NSFont
        let colour: NSColor
        let output = NSMutableAttributedString()
        var pendingBreak = false
        var remainingBreaks = SentPreviewLine.lineLimit - 1
        var stopped = false

        mutating func write(_ blocks: [RichBlock]) {
            for block in blocks {
                if stopped { return }
                switch block {
                case .paragraph(let words), .heading(_, let words):
                    write(words, style: Style())
                case .details(let summary, let body):
                    write(summary, style: Style())
                    if !body.isEmpty { truncate() }
                case .quote(let inner):
                    write(inner)
                case .list(let style, let items):
                    for (index, item) in items.enumerated() {
                        if stopped { return }
                        let marker = switch style {
                        case .bulleted: "•\u{00a0}"
                        case .numbered(let start): "\(start.number(at: index)).\u{00a0}"
                        }
                        append(marker, style: Style())
                        write(item)
                    }
                case .codeBlock(_, let code):
                    append(code.revealForDisplay(), style: Style(code: true))
                case .maths(let source, _):
                    append(source.revealForDisplay(), style: Style())
                case .table, .rule:
                    continue
                }
                pendingBreak = true
            }
        }

        private mutating func write(_ inlines: [RichInline], style: Style) {
            for inline in inlines {
                if stopped { return }
                switch inline {
                case .text(let text):
                    append(text.revealForDisplay(), style: style)
                case .styled(let kind, let children):
                    var inner = style
                    switch kind {
                    case .bold: inner.bold = true
                    case .italic: inner.italic = true
                    case .strikethrough: inner.struck = true
                    case .underline: inner.underlined = true
                    case .code: inner.code = true
                    case .superscript, .subscript: break
                    }
                    write(children, style: inner)
                case .spoiler(let reason, _):
                    append(SpoilerFallback.text(for: reason), style: style)
                case .link(_, let children), .colored(_, let children):
                    write(children, style: style)
                case .mention(let target, _, _):
                    append(Self.pill(target, names: names), style: style)
                case .inlineImage(_, let alt, _):
                    append(alt.revealForDisplay(), style: style)
                case .maths(let source, _):
                    append(source.revealForDisplay(), style: style)
                case .lineBreak: pendingBreak = true
                }
            }
        }

        /// The words of a pill, as the transcript draws it.
        private static func pill(_ target: MentionTarget, names: any MentionNameLookup) -> String {
            if case .known(let name) = names.name(for: target), !name.revealForDisplay().isEmpty {
                let text = name.revealForDisplay()
                return switch target {
                case .user where !text.hasPrefix("@"): "@" + text
                case .room where !text.hasPrefix("#"): "#" + text
                case .user, .room, .event, .roomNotification: text
                }
            }
            return switch target {
            case .user(let user): user.rawValue
            case .room(let room, _), .event(let room, _, _): room.rawValue
            case .roomNotification: MentionTarget.roomNotificationText
            }
        }

        private mutating func truncate() {
            guard !stopped else { return }
            emit("…", style: Style())
            stopped = true
        }

        private mutating func append(_ text: String, style: Style) {
            if text.first?.isNewline == true { pendingBreak = true }
            for (index, part) in text.split(maxSplits: SentPreviewLine.lineLimit, whereSeparator: \.isNewline).enumerated() {
                if index > 0 { pendingBreak = true }
                if pendingBreak, output.length > 0 {
                    guard remainingBreaks > 0 else { truncate(); return }
                    emit("\n", style: Style())
                    remainingBreaks -= 1
                }
                pendingBreak = false
                emit(String(part), style: style)
            }
            if text.last?.isNewline == true { pendingBreak = true }
        }

        private func emit(_ text: String, style: Style) {
            guard !text.isEmpty else { return }
            var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: colour, .font: font]
            if style.code {
                // A chip sits a little apart from the words beside it, as Slack's margin keeps it.
                let chip = NSMutableAttributedString(attributedString: SentPreviewLine.chip(text, rowFont: font, attributes: attributes))
                if output.length > 0 {
                    output.addAttribute(.kern, value: 2, range: NSRange(location: output.length - 1, length: 1))
                }
                chip.addAttribute(.kern, value: 2, range: NSRange(location: 0, length: chip.length))
                output.append(chip)
                return
            } else {
                var traits: NSFontDescriptor.SymbolicTraits = []
                if style.bold { traits.insert(.bold) }
                if style.italic { traits.insert(.italic) }
                if !traits.isEmpty {
                    let descriptor = font.fontDescriptor.withSymbolicTraits(traits)
                    attributes[.font] = NSFont(descriptor: descriptor, size: font.pointSize) ?? font
                }
            }
            if style.struck { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if style.underlined { attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue }
            output.append(NSAttributedString(string: text, attributes: attributes))
        }
    }
}
