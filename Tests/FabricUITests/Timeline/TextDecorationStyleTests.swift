import AppKit
import FabricCore
import FabricRichText
import FabricTextLayout
import FabricUI
import Testing

/// How the timeline's text view paints decorations (ES 1.7.4, `mentions.md`: clients should display mentions
/// differently from other elements, for example with a background colour unlike a normal link's).
@MainActor
struct TextDecorationStyleTests {
    /// The sRGB components of `color` in the aqua appearance, for comparing colours across colour spaces.
    static func components(_ color: NSColor) -> [Double] {
        var result: [Double] = []
        NSAppearance(named: .aqua)?.performAsCurrentDrawingAppearance {
            let srgb = color.usingColorSpace(.sRGB)
            result = [srgb?.redComponent, srgb?.greenComponent, srgb?.blueComponent, srgb?.alphaComponent].map { Double($0 ?? -1) }
        }
        return result
    }

    /// A pill is painted behind its text in the mention fill, a colour neither a link's text nor the label's; a pill
    /// naming the account's user on another person's message takes the yellow fill instead (DESIGN C41), and so does
    /// `@room`, which names everyone as Slack's @here does (`messages/024`).
    @Test func pillDrawsBehindTextInAMentionFillThatLinksDoNotGet() throws {
        // Arrange
        let me = try UserId("@me:fabric.test")
        let other = DecorationKind.pill(.user(try UserId("@alice:fabric.test")))
        let own = DecorationKind.pill(.user(me))

        // Act
        let behind = TextDecorationStyle.isBehindText(other)
        let otherFill = Self.components(TextDecorationStyle.color(of: other, ownMention: .user(me)))
        let ownFill = Self.components(TextDecorationStyle.color(of: own, ownMention: .user(me)))
        let unmarked = Self.components(TextDecorationStyle.color(of: own))
        let everyone = Self.components(TextDecorationStyle.color(of: .pill(.roomNotification), ownMention: .user(me)))

        // Assert
        #expect(behind)
        #expect(otherFill == Self.components(FabricColor.color(.mentionOtherFill)))
        #expect(ownFill == Self.components(FabricColor.color(.mentionSelfFill)))
        #expect(unmarked == otherFill)
        #expect(everyone == ownFill)
        #expect(otherFill != Self.components(NSColor.linkColor))
        #expect(otherFill != Self.components(NSColor.labelColor))
    }

    /// A mention of you looks the same wherever it is read (A149): the Mentions card's excerpt says "@name", as the
    /// transcript's pill does, marked whole; and in light the pill is Slack's yellow highlight with dark ink, never the
    /// blue of a mention of someone else.
    @Test func aMentionOfYouReadsAsAtNameOnTheYellowHighlight() throws {
        // Arrange
        let me = try UserId("@paper:fabric.test")
        let document = RichDocument(blocks: [.paragraph([.mention(.user(me), [.text("Paper Fox")]), .text(": mention 7")])])

        // Act
        let excerpt = VisibleText.shown(of: document, marking: .user(me))
        let marked = excerpt.mentions.first.map { (excerpt.text as NSString).substring(with: NSRange(location: $0.lowerBound, length: $0.count)) }
        let fill = Self.components(FabricColor.color(.mentionSelfFill))
        let ink = Self.components(FabricColor.color(.mentionSelfText))
        let other = Self.components(FabricColor.color(.mentionOtherText))

        // Assert
        #expect(excerpt.text == "@Paper Fox: mention 7")
        #expect(marked == "@Paper Fox")
        #expect(fill.count >= 3 && fill[0] > 0.9 && fill[1] > 0.85 && fill[2] < 0.75, "the fill is a yellow: \(fill)")
        #expect(ink.count >= 3 && ink[2] < ink[0], "the ink is dark and warm, not blue: \(ink)")
        #expect(ink != other)
    }

    /// The transcript bakes the colour roles into its lines, never a blue of its own (DESIGN 2.6.7, 2.6.9): in dark, a
    /// link is the `link` role's #2BA5CE, the blue of Settings' and sign-in's links, and a person's pill text is
    /// `mentionOtherText`'s; a pill naming the account's user takes `mentionSelfText` over its stretch, the link beside
    /// it keeping its own ink.
    @Test func transcriptInksAreTheColourRoles() throws {
        // Arrange
        let me = try UserId("@me:fabric.test")
        let alice = try UserId("@alice:fabric.test")
        let document = RichDocument(blocks: [
            .paragraph([
                RichInline.link(try LinkURL("https://example.org"), [.text(UserText("spec"))]), .text(UserText(" ")),
                .mention(.user(alice), [.text(UserText("Alice"))]), .text(UserText(" ")), .mention(.user(me), [.text(UserText("Me"))]),
            ])
        ])
        let sheet = StyleSheet.transcript(textSize: .standard, appearance: .dark)
        func srgb(_ value: SRGBValue) -> [Double] {
            [value.red, value.green, value.blue].map { (Double($0) * 255).rounded() }
        }
        func srgb(_ ink: InkColour) -> [Double] {
            [ink.red, ink.green, ink.blue].map { ($0 * 255).rounded() }
        }

        // Act
        let prepared = TextLayoutEngine.preparedText(
            for: LayoutRequest(document: document, width: try LayoutWidth(points: 600), style: sheet, names: NoMentionNames(), details: .allCollapsed))
        let line = try #require(prepared.lines.first)
        let own = TextDecorationStyle.ownPillRects(in: prepared, ownMention: .user(me))
        let inks = line.inkSegments.map { TextDecorationStyle.ink(of: $0, in: line, ownPills: own) }
        let named = inks.compactMap { ink -> [Double]? in
            guard case .named(let colour) = ink, let parts = colour.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components
            else {
                return nil
            }
            return parts.prefix(3).map { (Double($0) * 255).rounded() }
        }

        // Assert
        #expect(srgb(sheet.inks.link) == srgb(FabricColor.resolved(.link, in: .dark)))
        #expect(srgb(sheet.inks.link) == [0x2B, 0xA5, 0xCE])
        #expect(srgb(sheet.inks.mention) == srgb(FabricColor.resolved(.mentionOtherText, in: .dark)))
        #expect(named == [srgb(sheet.inks.link), srgb(sheet.inks.mention)])
        #expect(inks.filter { $0 == .ownMention }.count == 1)
        #expect(inks.last == .ownMention)
    }
}
