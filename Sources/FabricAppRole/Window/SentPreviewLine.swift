internal import AppKit
internal import FabricCore
internal import FabricRichText
internal import FabricUI

/// A sent message's row text as Slack's Sent tab writes it (`surfaces/sent-1.png`): its first line only, "…" after it
/// when the message goes on, bold, italic, struck and underlined words and emoji kept, inline code in its chip's
/// colours, and the structure of lists, quotes and code blocks dropped (a list's first item, a quote's first line and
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
                attributes[.font] = FabricFont.font(.inlineCode)
                attributes[.foregroundColor] = FabricColor.color(.inlineCodeText)
                attributes[.backgroundColor] = FabricColor.color(.inlineCodeFill)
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
