import AppKit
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

    /// A pill is painted behind its text in a translucent tint, a colour neither a link's text nor the label's.
    @Test func pillDrawsBehindTextInATintThatLinksDoNotGet() {
        // Arrange
        let pill = DecorationKind.pill(.roomNotification)

        // Act
        let behind = TextDecorationStyle.isBehindText(pill)
        let fill = Self.components(TextDecorationStyle.color(of: pill))

        // Assert
        #expect(behind)
        #expect(fill.count == 4)
        #expect((0.05..<0.5).contains(fill.last ?? 0))
        #expect(fill != Self.components(NSColor.linkColor))
        #expect(fill != Self.components(NSColor.labelColor))
    }
}
