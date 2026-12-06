internal import AppKit
internal import FabricCore
internal import FabricRichText
internal import FabricUI

/// A sent message's row text as Slack's Sent tab writes it (`surfaces/sent-1.png`): its first line only, "…" after it
/// when the message goes on, bold, italic, struck and underlined words and emoji kept, inline code as Slack's chip
/// (its edge, corners and side padding; `chip`), and the structure of lists, quotes and code blocks dropped (a list's first item, a quote's first line and
/// a code block's first line stand as the line). Mentions read as the transcript's pills, "@name" and "#room", and
/// links as their words, in the row's own colour.
///
/// ```swift
/// SentPreviewLine.text(of: document, names: mentionNames, font: font, colour: grey)
/// // "Release checklist 📋…", its first two words bold
/// ```
@MainActor
enum SentPreviewLine {
    /// The row text of `document`, its pills named by `names`, in `font` and `colour`.
    static func text(of document: RichDocument, names: any MentionNameLookup, font: NSFont, colour: NSColor) -> NSAttributedString {
        var writer = Writer(names: names, font: font, colour: colour)
        let more = writer.firstLine(of: document.blocks)
        if more {
            writer.append("…", style: Style())
        }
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
        /// Bold.
        var bold = false
        /// Italic.
        var italic = false
        /// Struck through.
        var struck = false
        /// Underlined.
        var underlined = false
        /// Inline code.
        var code = false
    }

    /// Writes the first line and reports whether anything follows it.
    private struct Writer {
        /// The pills' names.
        let names: any MentionNameLookup
        /// The row's font.
        let font: NSFont
        /// The row's colour.
        let colour: NSColor
        /// The text so far.
        let output = NSMutableAttributedString()

        /// Writes the first line of `blocks`; true when more of the message follows it.
        mutating func firstLine(of blocks: [RichBlock]) -> Bool {
            for (index, block) in blocks.enumerated() {
                let later = index < blocks.count - 1
                switch block {
                case .paragraph(let inlines), .heading(_, let inlines):
                    if inlines.isEmpty { continue }
                    return line(of: inlines) || later
                case .details(let summary, let body):
                    return line(of: summary) || !body.isEmpty || later
                case .quote(let inner):
                    return firstLine(of: inner) || later
                case .list(_, let items):
                    guard let first = items.first else { continue }
                    return firstLine(of: first) || items.count > 1 || later
                case .codeBlock(_, let code):
                    let lines = code.revealForDisplay().split(separator: "\n", omittingEmptySubsequences: false)
                    append(String(lines.first ?? ""), style: Style(code: true))
                    return lines.count > 1 || later
                case .maths(let source, _):
                    append(source.revealForDisplay(), style: Style())
                    return later
                case .table, .rule:
                    continue
                }
            }
            return false
        }

        /// Writes `inlines` up to their first line break; true when words follow it.
        private mutating func line(of inlines: [RichInline]) -> Bool {
            var stopped = false
            write(inlines, style: Style(), stopped: &stopped)
            return stopped
        }

        /// Writes `inlines` in `style`, setting `stopped` at the first line break that has words after it.
        private mutating func write(_ inlines: [RichInline], style: Style, stopped: inout Bool) {
            for (index, inline) in inlines.enumerated() where !stopped {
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
                    write(children, style: inner, stopped: &stopped)
                case .link(_, let children), .colored(_, let children), .spoiler(_, let children):
                    write(children, style: style, stopped: &stopped)
                case .mention(let target, _, _):
                    append(Self.pill(target, names: names), style: style)
                case .inlineImage(_, let alt, _):
                    append(alt.revealForDisplay(), style: style)
                case .maths(let source, _):
                    append(source.revealForDisplay(), style: style)
                case .lineBreak:
                    if inlines[(index + 1)...].contains(where: { $0 != .lineBreak }) {
                        stopped = true
                    }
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

        /// Appends `text` in `style`.
        mutating func append(_ text: String, style: Style) {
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
