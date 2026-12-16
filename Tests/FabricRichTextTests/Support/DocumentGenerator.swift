import FabricCore
import FabricProtocol
import FabricTestTime

@testable import FabricRichText

/// Random documents in the canonical form the parser produces: words separated by single spaces, no space at
/// a line edge, no empty wrappers, no trailing line breaks, no nested links and no text a scanner would turn
/// into a link. Fabric's subset round-trips losslessly through HTML exactly for these (RENDER-04).
struct DocumentGenerator {
    /// The randomness.
    var random: SplitMix64

    /// Words of the generated text: markup characters, quotes, entities-to-be, non-Latin scripts, emoji and a
    /// no-break space, but no `@`, `#`, `!`, `:` or `www.` that the link scanner would pick up.
    static let words = [
        "alpha", "beta", "gamma", "x&y", "<tag>", "\"q\"", "it's", "caf\u{E9}", "\u{65E5}\u{672C}", "\u{5E9}\u{5DC}\u{5D5}\u{5DD}",
        "\u{1F642}", "a\u{A0}b", "1.5", "&amp;", "a>b", "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", "tab\u{2003}em",
    ]

    /// Link destinations.
    static let urls = ["https://example.org/a?b=c&d=e", "http://example.com", "mailto:someone@example.org", "ftp://files.example.net/x"]

    /// A document of one to four blocks.
    mutating func document() -> RichDocument {
        RichDocument(blocks: blocks(count: Int.random(in: 1...4, using: &random), depth: 0))
    }

    /// `count` blocks nested at `depth`.
    private mutating func blocks(count: Int, depth: Int) -> [RichBlock] {
        (0..<count).map { _ in block(depth: depth) }
    }

    /// One block; containers only above depth 3.
    private mutating func block(depth: Int) -> RichBlock {
        let kind = depth >= 3 ? Int.random(in: 0...2, using: &random) : Int.random(in: 0...9, using: &random)
        switch kind {
        case 0, 1:
            return .paragraph(inlines(depth: 0, links: .allowed))
        case 2:
            return .codeBlock(
                random.chance(1, in: 2) ? .unspecified : .named(Self.language), UserText(codeText()))
        case 3:
            return .heading(random.pick(HeadingLevel.allCases), inlines(depth: 0, links: .allowed))
        case 4:
            return .quote(blocks(count: Int.random(in: 1...2, using: &random), depth: depth + 1))
        case 5:
            let style: ListStyle = random.chance(1, in: 2) ? .bulleted : .numbered(start: Self.start(Int.random(in: -3...20, using: &random)))
            let items = (0..<Int.random(in: 1...3, using: &random)).map { _ in
                blocks(count: Int.random(in: 0...2, using: &random), depth: depth + 1)
            }
            return .list(style, items: items)
        case 6:
            return .table(table(depth: depth))
        case 7:
            return .details(
                summary: random.chance(1, in: 4) ? [] : inlines(depth: 0, links: .allowed),
                body: blocks(count: Int.random(in: 0...2, using: &random), depth: depth + 1))
        case 8:
            return .rule
        default:
            return .maths(
                source: UserText("\\frac{\"a\"}{b} & <c>"), fallback: blocks(count: Int.random(in: 0...1, using: &random), depth: depth + 1))
        }
    }

    /// A table with at least one row or a caption, so it survives parsing.
    private mutating func table(depth: Int) -> RichTable {
        let row = { (generator: inout DocumentGenerator) in
            RichTableRow(
                cells: (0..<Int.random(in: 0...3, using: &generator.random)).map { _ in
                    RichTableCell(
                        role: generator.random.chance(1, in: 3) ? .header : .data,
                        content: generator.blocks(count: Int.random(in: 0...1, using: &generator.random), depth: depth + 1))
                })
        }
        let header = (0..<Int.random(in: 0...1, using: &random)).map { _ in row(&self) }
        let body = (0..<Int.random(in: 1...2, using: &random)).map { _ in row(&self) }
        let caption: TableCaption = random.chance(1, in: 2) ? .present(inlines(depth: 0, links: .allowed)) : .absent
        return RichTable(caption: caption, header: header, body: body)
    }

    /// Whether generated inline content may contain links and mentions.
    enum Links {
        /// Links and mentions may appear.
        case allowed
        /// Inside a link or mention: none.
        case forbidden
    }

    /// Canonical inline content: one to five atoms, single spaces between some of them, line breaks only
    /// between atoms, adjacent text merged.
    private mutating func inlines(depth: Int, links: Links) -> [RichInline] {
        let count = Int.random(in: 1...5, using: &random)
        var result: [RichInline] = []
        for index in 0..<count {
            if index > 0 {
                if random.chance(1, in: 6) {
                    result.append(.lineBreak)
                } else if random.chance(2, in: 3) {
                    result.append(.text(" "))
                }
            }
            result.append(atom(depth: depth, links: links))
        }
        return Self.merged(result)
    }

    /// One atom: a word, a wrapper around canonical content, an image, a mention, a link or inline maths.
    private mutating func atom(depth: Int, links: Links) -> RichInline {
        let wrappers = depth < 3
        switch Int.random(in: 0...10, using: &random) {
        case 0...3:
            return .text(random.pick(Self.words))
        case 4 where wrappers:
            return .styled(random.pick(InlineStyle.allCases), inlines(depth: depth + 1, links: links))
        case 5 where wrappers:
            let color = RGBColor(red: UInt8.random(in: 0...255, using: &random), green: 7, blue: 200)
            let colors: TextColors = random.chance(1, in: 2) ? .foreground(color) : .both(foreground: color, background: color)
            return .colored(colors, inlines(depth: depth + 1, links: links))
        case 6 where wrappers:
            let reason: SpoilerReason = random.chance(1, in: 2) ? .unstated : .stated(UserText("why \"so\""))
            return .spoiler(reason, inlines(depth: depth + 1, links: links))
        case 7:
            let alt = UserText(random.chance(1, in: 3) ? "" : "alt \"text\"")
            guard random.chance(1, in: 3) else {
                let size: DeclaredSize = random.chance(1, in: 2) ? .absent : .valid(Self.pixels)
                return .inlineImage(Self.mxc, alt: alt, kind: .picture(size))
            }
            return .inlineImage(Self.mxc, alt: alt, kind: .customEmote(title: random.chance(1, in: 2) ? nil : UserText(":cat_wave:")))
        case 8 where links == .allowed:
            return .mention(mentionTarget(), random.chance(1, in: 5) ? [] : inlines(depth: 3, links: .forbidden))
        case 9 where links == .allowed:
            return .link(Self.linkURL(random.pick(Self.urls)), inlines(depth: 3, links: .forbidden))
        case 10:
            return .maths(source: UserText("x^2 < \"y\""), fallback: inlines(depth: 3, links: .forbidden))
        default:
            return .text(random.pick(Self.words))
        }
    }

    /// A mention of a user, a room, an event or the whole room.
    private mutating func mentionTarget() -> MentionTarget {
        switch Int.random(in: 0...3, using: &random) {
        case 0: .user(Self.user)
        case 1: .room(.alias(Self.alias), via: [])
        case 2: .event(.id(Self.room), Self.event, via: [Self.server])
        default: .room(.id(Self.room), via: [Self.server])
        }
    }

    /// Code text with newlines, indentation and markup, sometimes starting or ending with a newline.
    private mutating func codeText() -> String {
        let lines = (0..<Int.random(in: 1...4, using: &random)).map { _ in
            random.pick(["  let x = 1", "if a < b && c > d {", "\t}", "", "\"quoted\" 'single'"])
        }
        return lines.joined(separator: "\n")
    }

    /// Adjacent text atoms merged into one.
    private static func merged(_ inlines: [RichInline]) -> [RichInline] {
        inlines.reduce(into: [RichInline]()) { result, inline in
            if case .text(let text) = inline, case .text(let previous) = result.last {
                result[result.count - 1] = .text(UserText(previous.revealForDisplay() + text.revealForDisplay()))
            } else {
                result.append(inline)
            }
        }
    }

    /// A fixed language name.
    static let language = try! CodeLanguageName("swift")
    /// A fixed image source.
    static let mxc = try! MxcUri("mxc://example.org/emoji_1")
    /// A fixed image size.
    static let pixels = try! PixelSize(width: 32, height: 24)
    /// A fixed user.
    static let user = try! UserId("@alice:example.org")
    /// A fixed alias.
    static let alias = try! RoomAlias("#room:example.org")
    /// A fixed room.
    static let room = try! RoomId("!opaque:example.org")
    /// A fixed event.
    static let event = try! EventId("$event1")
    /// A fixed server.
    static let server = try! ServerName("example.org")

    /// A list start.
    static func start(_ value: Int) -> ListStart {
        try! ListStart(value)
    }

    /// A link destination.
    static func linkURL(_ text: String) -> LinkURL {
        try! LinkURL(text)
    }
}
