internal import FabricCore

/// A typed `#name` that names a joined room exactly, linked when the message is sent as a room picked from the `#` list
/// is, as Slack links a typed channel name. The `#` starts a word; the longest name that ends at a word's edge wins, and
/// a name followed by `:` and more text is an alias, left as typed. Code, links and pills keep their text.
///
/// ```swift
/// let names = TypedRoomLinks.names(in: document)                         // ["design", "design-review", ...]
/// let sent = TypedRoomLinks.linked(document) { found[$0] }               // "#design-review" as a room mention
/// ```
package enum TypedRoomLinks {
    /// How far past its `#` a name may reach.
    private static let longestName = 100

    /// Every text a `#` in `document` could name: from after each `#` that starts a word up to each later word edge.
    package static func names(in document: RichDocument) -> Set<String> {
        var names: Set<String> = []
        for text in texts(of: document.blocks) {
            for start in starts(in: text) {
                names.formUnion(ends(in: text, after: start).map { String(text[start..<$0]) })
            }
        }
        return names
    }

    /// `document` with each typed `#name` that `room` knows replaced by its room's mention, shown as `#name`.
    package static func linked(_ document: RichDocument, room: (String) -> MentionTarget?) -> RichDocument {
        RichDocument(blocks: document.blocks.map { linked($0, room: room) })
    }

    /// `block` with its text's room names linked; code blocks and the rest keep their text.
    private static func linked(_ block: RichBlock, room: (String) -> MentionTarget?) -> RichBlock {
        switch block {
        case .paragraph(let inlines): .paragraph(linked(inlines, room: room))
        case .heading(let level, let inlines): .heading(level, linked(inlines, room: room))
        case .quote(let blocks): .quote(blocks.map { linked($0, room: room) })
        case .list(let style, let items): .list(style, items: items.map { $0.map { linked($0, room: room) } })
        case .codeBlock, .table, .details, .rule, .maths: block
        }
    }

    /// `inlines` with their text's room names linked, outside code, links and pills.
    private static func linked(_ inlines: [RichInline], room: (String) -> MentionTarget?) -> [RichInline] {
        inlines.flatMap { inline -> [RichInline] in
            switch inline {
            case .text(let text): linked(text.revealForDisplay(), room: room)
            case .styled(.code, _): [inline]
            case .styled(let style, let children): [.styled(style, linked(children, room: room))]
            case .colored(let colours, let children): [.colored(colours, linked(children, room: room))]
            case .spoiler(let reason, let children): [.spoiler(reason, linked(children, room: room))]
            case .link, .mention, .inlineImage, .maths, .lineBreak: [inline]
            }
        }
    }

    /// `text` split into its plain stretches and the mentions of the rooms it names.
    private static func linked(_ text: String, room: (String) -> MentionTarget?) -> [RichInline] {
        var out: [RichInline] = []
        var plainStart = text.startIndex
        var resume = text.startIndex
        for start in starts(in: text) where start > resume {
            // The longest name the room list knows.
            guard let end = ends(in: text, after: start).reversed().first(where: { room(String(text[start..<$0])) != nil }),
                let target = room(String(text[start..<end]))
            else {
                continue
            }
            let hash = text.index(before: start)
            if plainStart < hash { out.append(.text(UserText(String(text[plainStart..<hash])))) }
            out.append(.mention(target, [.text(UserText(String(text[hash..<end])))]))
            plainStart = end
            resume = end
        }
        if plainStart < text.endIndex { out.append(.text(UserText(String(text[plainStart...])))) }
        return out.isEmpty ? [] : out
    }

    /// Where each name starts: just after a `#` at the start of `text` or after a space or opening mark.
    private static func starts(in text: String) -> [String.Index] {
        var starts: [String.Index] = []
        var previous: Character?
        for index in text.indices {
            let character = text[index]
            if character == "#", previous.map(opensWord) ?? true {
                let next = text.index(after: index)
                if next < text.endIndex { starts.append(next) }
            }
            previous = character
        }
        return starts
    }

    /// Where a name from `start` may end, nearest first: before each character that is not a letter or digit, and at the
    /// end, within `longestName`, leaving out an end followed by `:` and more text, which makes an alias.
    private static func ends(in text: String, after start: String.Index) -> [String.Index] {
        var ends: [String.Index] = []
        var index = start
        var length = 0
        while index < text.endIndex, length < longestName {
            let next = text.index(after: index)
            length += 1
            let edge = next == text.endIndex || !isNameCharacter(text[next])
            if edge, !startsAlias(text, at: next) { ends.append(next) }
            index = next
        }
        return ends
    }

    /// Whether a `:` followed by more than a space sits at `index`.
    private static func startsAlias(_ text: String, at index: String.Index) -> Bool {
        guard index < text.endIndex, text[index] == ":" else { return false }
        let after = text.index(after: index)
        return after < text.endIndex && !text[after].isWhitespace
    }

    /// Letters and digits keep a word going.
    private static func isNameCharacter(_ character: Character) -> Bool {
        character.isLetter || character.isNumber
    }

    /// Whether a `#` after `character` starts a word.
    private static func opensWord(_ character: Character) -> Bool {
        character.isWhitespace || "([{\"'“‘".contains(character)
    }

    /// The text of `blocks` a `#` can be typed in: outside code, links and pills.
    private static func texts(of blocks: [RichBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            switch block {
            case .paragraph(let inlines), .heading(_, let inlines): texts(of: inlines)
            case .quote(let blocks): texts(of: blocks)
            case .list(_, let items): items.flatMap { texts(of: $0) }
            case .codeBlock, .table, .details, .rule, .maths: []
            }
        }
    }

    /// The text of `inlines` outside code, links and pills.
    private static func texts(of inlines: [RichInline]) -> [String] {
        inlines.flatMap { inline -> [String] in
            switch inline {
            case .text(let text): [text.revealForDisplay()]
            case .styled(.code, _): []
            case .styled(_, let children), .colored(_, let children), .spoiler(_, let children): texts(of: children)
            case .link, .mention, .inlineImage, .maths, .lineBreak: []
            }
        }
    }
}
