package import FabricCore

/// The document an agent's Markdown sends (agent access 6.5, 15.6): the composer's "Paste as Formatted Markdown" subset
/// (`MarkdownShortcuts.document(typing:settings:)` with every shortcut on, headings included), then each full Matrix ID
/// of a current member written in a text run turned into that member's mention pill, so `m.mentions` names exactly the
/// members the text names. Nothing else becomes a mention: `@room` stays plain text (a room mention needs its own power
/// check), and an ID of someone who is not a member stays text, so an agent cannot ping a stranger by writing an ID.
///
/// The work follows the text, never the room: `candidates(in:)` lists the IDs the text runs write, the caller looks only
/// those up among the room's members, and the pills are found by looking each ID written at a word's start up in that
/// set, never by trying every member at every `@`.
///
/// ```swift
/// let present = try await facts.presentMembers(among: AgentMarkdown.candidates(in: text))
/// let document = AgentMarkdown.document(markdown: text, members: present)   // "**hi** @bob:x.org" → bold "hi", pill bob
/// ```
package enum AgentMarkdown {
    /// The settings an agent's text is typed with: every shortcut on, headings too, since an agent writes Markdown on
    /// purpose rather than typing `#room` at a line start.
    static let settings = ShortcutSettings(formatAsYouType: .enabled, headings: .enabled)
    /// The longest full Matrix ID, in characters (a user ID is at most 255 bytes, so at most 255 characters).
    static let longestIdentifier = 255

    /// The full Matrix IDs the text runs of `markdown`'s document write at the start of a word, each ending where an
    /// identifier may end: the only IDs `document(markdown:members:)` can turn into pills.
    package static func candidates(in markdown: UserText) -> Set<UserId> {
        var found: Set<UserId> = []
        for text in textRuns(of: typed(markdown).blocks) {
            let characters = Array(text)
            for index in characters.indices where characters[index] == "@" && startsWord(before: index, in: characters) {
                let limit = runEnd(from: index, in: characters)
                var hasServer = false
                var end = index + 1
                while end <= limit {
                    hasServer = hasServer || characters[end - 1] == ":"
                    if hasServer, ends(at: end, in: characters), let user = try? UserId(String(characters[index..<end])) {
                        found.insert(user)
                    }
                    end += 1
                }
            }
        }
        return found
    }

    /// The document of `markdown` with the IDs of `members` as pills.
    package static func document(markdown: UserText, members: Set<UserId>) -> RichDocument {
        let typed = typed(markdown)
        guard !members.isEmpty else {
            return typed
        }
        let mentions = Mentions(members: members)
        return RichDocument(blocks: typed.blocks.map { pills(in: $0, mentions: mentions) })
    }

    /// Whether `document` shows nothing once sent: no visible character but whitespace.
    package static func isEmpty(_ document: RichDocument) -> Bool {
        VisibleText.of(document).unicodeScalars.allSatisfy { $0.properties.isWhitespace }
    }

    /// The document `markdown` types, before any pill.
    private static func typed(_ markdown: UserText) -> RichDocument {
        MarkdownShortcuts.document(typing: markdown.revealForDisplay(), settings: settings)
    }

    /// The text of every text run of `blocks` that pills may come from: code, links and existing mentions excluded.
    private static func textRuns(of blocks: [RichBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .paragraph(let content), .heading(_, let content): textRuns(of: content)
            case .quote(let blocks): textRuns(of: blocks)
            case .list(_, let items): items.flatMap { textRuns(of: $0) }
            case .codeBlock, .table, .details, .rule, .maths: []
            }
        }
    }

    /// The text of every text run of `inlines` that pills may come from.
    private static func textRuns(of inlines: [RichInline]) -> [String] {
        inlines.flatMap { inline -> [String] in
            switch inline {
            case .text(let text): [text.revealForDisplay()]
            case .styled(.code, _): []
            case .styled(_, let children), .colored(_, let children), .spoiler(_, let children): textRuns(of: children)
            case .link, .mention, .inlineImage, .maths, .lineBreak: []
            }
        }
    }

    /// `block` with member IDs in its text runs as pills; code is left as written.
    private static func pills(in block: RichBlock, mentions: Mentions) -> RichBlock {
        switch block {
        case .paragraph(let content): .paragraph(pills(in: content, mentions: mentions))
        case .heading(let level, let content): .heading(level, pills(in: content, mentions: mentions))
        case .quote(let blocks): .quote(blocks.map { pills(in: $0, mentions: mentions) })
        case .list(let style, let items): .list(style, items: items.map { item in item.map { pills(in: $0, mentions: mentions) } })
        case .codeBlock, .table, .details, .rule, .maths: block
        }
    }

    /// `inlines` with member IDs in their text runs as pills; links, mentions and inline code keep their text.
    private static func pills(in inlines: [RichInline], mentions: Mentions) -> [RichInline] {
        inlines.flatMap { inline -> [RichInline] in
            switch inline {
            case .text(let text): return split(text.revealForDisplay(), mentions: mentions)
            case .styled(.code, _): return [inline]
            case .styled(let style, let children): return [.styled(style, pills(in: children, mentions: mentions))]
            case .colored(let colors, let children): return [.colored(colors, pills(in: children, mentions: mentions))]
            case .spoiler(let reason, let children): return [.spoiler(reason, pills(in: children, mentions: mentions))]
            case .link, .mention, .inlineImage, .maths, .lineBreak: return [inline]
            }
        }
    }

    /// `text` split into text runs and pills: an ID matches at an `@` that starts a word and ends where the server name
    /// does, the longest member ID first, so `@bob:x.org` never matches inside `@bob:x.org.uk`. Each `@` looks up only
    /// the lengths a member ID has that fit before the next whitespace, so the work follows the text.
    private static func split(_ text: String, mentions: Mentions) -> [RichInline] {
        let characters = Array(text)
        var result: [RichInline] = []
        var run = ""
        var index = 0
        while index < characters.count {
            if characters[index] == "@", startsWord(before: index, in: characters), let (user, length) = mentions.member(at: index, in: characters) {
                if !run.isEmpty {
                    result.append(.text(UserText(run)))
                    run = ""
                }
                result.append(.mention(.user(user), [.text(UserText(String(characters[index..<(index + length)])))]))
                index += length
                continue
            }
            run.append(characters[index])
            index += 1
        }
        if !run.isEmpty {
            result.append(.text(UserText(run)))
        }
        return result
    }

    /// Whether the character before `index` cannot belong to an identifier, so an `@` there starts one.
    static func startsWord(before index: Int, in characters: [Character]) -> Bool {
        guard index > 0 else {
            return true
        }
        let previous = characters[index - 1]
        return !(previous.isLetter || previous.isNumber || "_.-=/+@:".contains(previous))
    }

    /// The end of the run an identifier at `index` may take: the next whitespace, at most the longest identifier on.
    static func runEnd(from index: Int, in characters: [Character]) -> Int {
        var end = index
        let limit = min(characters.count, index + longestIdentifier)
        while end < limit, !characters[end].isWhitespace {
            end += 1
        }
        return end
    }

    /// Whether an identifier may end just before `end`: the server name does not go on there with a letter, a digit, a
    /// `-` or a bracket, a port (`:` and a digit) or another label (`.` and a letter).
    static func ends(at end: Int, in characters: [Character]) -> Bool {
        guard end < characters.count else {
            return true
        }
        let next = characters[end]
        let continues = next.isLetter || next.isNumber || next == "-" || next == "[" || next == "]"
        let following = end + 1 < characters.count ? characters[end + 1] : nil
        let portContinues = next == ":" && following?.isNumber == true
        let dotContinues = next == "." && following?.isLetter == true
        return !continues && !portContinues && !dotContinues
    }
}

/// The members a document's pills may name, by their full ID, with the lengths those IDs have, longest first.
private struct Mentions {
    /// The members by their full ID.
    private let byText: [String: UserId]
    /// The lengths, in characters, of the members' IDs, longest first.
    private let lengths: [Int]

    /// The pills of `members`.
    init(members: Set<UserId>) {
        byText = Dictionary(uniqueKeysWithValues: members.map { ($0.rawValue, $0) })
        lengths = Set(members.map(\.rawValue.count)).sorted(by: >)
    }

    /// The member whose ID is written at `index`, ending where an identifier may end, and its length; the longest such
    /// ID first. Only the lengths that fit before the next whitespace are looked up.
    func member(at index: Int, in characters: [Character]) -> (UserId, Int)? {
        let limit = AgentMarkdown.runEnd(from: index, in: characters)
        for length in lengths where index + length <= limit {
            let end = index + length
            guard AgentMarkdown.ends(at: end, in: characters), let user = byText[String(characters[index..<end])] else {
                continue
            }
            return (user, length)
        }
        return nil
    }
}
