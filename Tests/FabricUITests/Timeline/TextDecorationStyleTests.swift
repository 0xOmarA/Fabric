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
}
