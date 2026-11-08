package import FabricCore

/// The document an agent's Markdown sends (agent access 6.5, 15.6): the composer's "Paste as Formatted Markdown" subset
/// (`MarkdownShortcuts.document(typing:settings:)` with every shortcut on, headings included), then each full Matrix ID
/// of a current member written in a text run turned into that member's mention pill, so `m.mentions` names exactly the
/// members the text names. Nothing else becomes a mention: `@room` stays plain text (a room mention needs its own power
/// check), and an ID of someone who is not a member stays text, so an agent cannot ping a stranger by writing an ID.
///
/// ```swift
/// let document = AgentMarkdown.document(markdown: text, members: [bob])   // "**hi** @bob:x.org" → bold "hi", pill bob
/// ```
package enum AgentMarkdown {
    /// The settings an agent's text is typed with: every shortcut on, headings too, since an agent writes Markdown on
    /// purpose rather than typing `#room` at a line start.
    static let settings = ShortcutSettings(formatAsYouType: .enabled, headings: .enabled)

    /// The document of `markdown` with the IDs of `members` as pills.
    package static func document(markdown: UserText, members: Set<UserId>) -> RichDocument {
        let typed = MarkdownShortcuts.document(typing: markdown.revealForDisplay(), settings: settings)
        guard !members.isEmpty else {
            return typed
        }
        let identifiers = members.map(\.rawValue).sorted { $0.count > $1.count }
        let byText = Dictionary(uniqueKeysWithValues: members.map { ($0.rawValue, $0) })
        return RichDocument(blocks: typed.blocks.map { pills(in: $0, identifiers: identifiers, byText: byText) })
    }

    /// Whether `document` shows nothing once sent: no visible character but whitespace.
    package static func isEmpty(_ document: RichDocument) -> Bool {
        VisibleText.of(document).unicodeScalars.allSatisfy { $0.properties.isWhitespace }
    }

    /// `block` with member IDs in its text runs as pills; code is left as written.
    private static func pills(in block: RichBlock, identifiers: [String], byText: [String: UserId]) -> RichBlock {
        switch block {
        case .paragraph(let content): .paragraph(pills(in: content, identifiers: identifiers, byText: byText))
        case .heading(let level, let content): .heading(level, pills(in: content, identifiers: identifiers, byText: byText))
        case .quote(let blocks): .quote(blocks.map { pills(in: $0, identifiers: identifiers, byText: byText) })
        case .list(let style, let items):
            .list(style, items: items.map { item in item.map { pills(in: $0, identifiers: identifiers, byText: byText) } })
        case .codeBlock, .table, .details, .rule, .maths: block
        }
    }

    /// `inlines` with member IDs in their text runs as pills; links, mentions and inline code keep their text.
    private static func pills(in inlines: [RichInline], identifiers: [String], byText: [String: UserId]) -> [RichInline] {
        inlines.flatMap { inline -> [RichInline] in
            switch inline {
            case .text(let text): return split(text.revealForDisplay(), identifiers: identifiers, byText: byText)
            case .styled(.code, _): return [inline]
            case .styled(let style, let children): return [.styled(style, pills(in: children, identifiers: identifiers, byText: byText))]
            case .colored(let colors, let children): return [.colored(colors, pills(in: children, identifiers: identifiers, byText: byText))]
            case .spoiler(let reason, let children): return [.spoiler(reason, pills(in: children, identifiers: identifiers, byText: byText))]
            case .link, .mention, .inlineImage, .maths, .lineBreak: return [inline]
            }
        }
    }

    /// `text` split into text runs and pills: an ID matches at an `@` that starts a word and ends where the server name
    /// does, the longest member ID first, so `@bob:x.org` never matches inside `@bob:x.org.uk`.
    private static func split(_ text: String, identifiers: [String], byText: [String: UserId]) -> [RichInline] {
        var result: [RichInline] = []
        var run = ""
        var index = text.startIndex
        while index < text.endIndex {
            if text[index] == "@", startsWord(before: index, in: text),
                let match = identifiers.first(where: { matches($0, at: index, in: text) }), let user = byText[match]
            {
                if !run.isEmpty {
                    result.append(.text(UserText(run)))
                    run = ""
                }
                result.append(.mention(.user(user), [.text(UserText(match))]))
                index = text.index(index, offsetBy: match.count)
                continue
            }
            run.append(text[index])
            index = text.index(after: index)
        }
        if !run.isEmpty {
            result.append(.text(UserText(run)))
        }
        return result
    }

    /// Whether the character before `index` cannot belong to an identifier, so an `@` there starts one.
    private static func startsWord(before index: String.Index, in text: String) -> Bool {
        guard index > text.startIndex else {
            return true
        }
        let previous = text[text.index(before: index)]
        return !(previous.isLetter || previous.isNumber || "_.-=/+@:".contains(previous))
    }

    /// Whether `identifier` is written at `index` and the server name ends with it.
    private static func matches(_ identifier: String, at index: String.Index, in text: String) -> Bool {
        guard text[index...].hasPrefix(identifier) else {
            return false
        }
        let end = text.index(index, offsetBy: identifier.count)
        guard end < text.endIndex else {
            return true
        }
        let next = text[end]
        let continues = next.isLetter || next.isNumber || next == "-" || next == "[" || next == "]"
        let following = text.index(after: end) < text.endIndex ? text[text.index(after: end)] : nil
        let portContinues = next == ":" && following?.isNumber == true
        let dotContinues = next == "." && following?.isLetter == true
        return !continues && !portContinues && !dotContinues
    }
}
