import AppKit
import FabricComponents
import FabricUI
import Testing

/// N28M-11: on the sidebar a read failure's notice (a space whose conversations could not be read) is drawn in the list's
/// own ink, its words and its warning sign alike, where the card's grey it took before was barely readable on the purple
/// pane; a notice on a card keeps the card's grey.
@MainActor
@Suite
struct SidebarRetryNoticeInkTests {
    /// The sidebar's notice reads in the list's text ink in both appearances; the card's in `metaText`.
    @Test(arguments: [false, true])
    func theSidebarNoticeTakesTheListInk(dark: Bool) throws {
        // Arrange
        let appearance = dark ? DesignAppearance.dark : .light
        let native = try #require(NSAppearance(named: dark ? .darkAqua : .aqua))
        let list = Self.srgb(FabricColor.resolved(.theme(.listText), in: appearance).color, in: native)
        let meta = Self.srgb(FabricColor.resolved(.fixed(.metaText), in: appearance).color, in: native)

        // Act
        let sidebar = makeInlineRetryNotice(sentence: "This space’s conversations couldn’t be loaded.", retry: nil, appearance: appearance, ink: .theme(.listText))
        let card = makeInlineRetryNotice(sentence: "Fabric couldn't load the members.", retry: nil, appearance: appearance)

        // Assert
        #expect(Self.words(of: sidebar.sentence, in: native) == list)
        #expect(Self.srgb(sidebar.glyph.contentTintColor, in: native) == list)
        #expect(Self.words(of: card.sentence, in: native) == meta)
    }

    /// The colour of `label`'s first word, drawn in `appearance`.
    static func words(of label: NSTextField, in appearance: NSAppearance) -> [Double] {
        srgb((try? AttributedString(label.attributedStringValue, including: \.appKit))?.runs.first?.appKit.foregroundColor, in: appearance)
    }

    /// `colour`'s sRGB numbers, rounded to bytes, as it draws in `appearance`; empty for no colour.
    static func srgb(_ colour: NSColor?, in appearance: NSAppearance) -> [Double] {
        var numbers: [Double] = []
        appearance.performAsCurrentDrawingAppearance {
            guard let rgb = colour?.usingColorSpace(.sRGB) else { return }
            numbers = [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent].map { ($0 * 255).rounded() }
        }
        return numbers
    }
}
