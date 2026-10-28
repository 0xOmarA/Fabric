import FabricCore
import FabricRichText
import Testing

@testable import FabricTextLayout

/// What the layout tells the view about an inline image (ES 1.7.4, `image_packs.md`): its source, alt text and kind,
/// so the view can fetch it and show an emote's title, or a picture's alt text, as a tooltip.
struct InlineImageLayoutTests {
    /// A custom emote as the specification's example sends it.
    static let emoteHTML = #"hi <img data-mx-emoticon src="mxc://s/a" alt="a waving cat" title="cat_wave" height="32">"#
    /// A picture, an emote without a title and a picture with neither title nor alt text.
    static let mixedHTML = """
        <img src="mxc://s/p" alt="a photo" width="40" height="20"> <img data-mx-emoticon src="mxc://s/e" alt="party"> \
        <img src="mxc://s/n" alt="">
        """
    /// The sources of `mixedHTML`.
    static let mixedSources = ["mxc://s/p", "mxc://s/e", "mxc://s/n"]
    /// The source of `emoteHTML`.
    static let emoteSource = "mxc://s/a"

    /// A custom emote's decoration carries its source, alt text and title, in a square one inline-object line height
    /// tall.
    @Test func customEmoteDecorationCarriesItsSourceAltAndTitle() throws {
        // Arrange
        let html = Self.emoteHTML
        let line = StyleMetrics(sheet: .standard).inlineObjectLineHeight

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let images = prepared.decorations.compactMap { decoration -> InlineImage? in
            guard case .inlineImage(let image) = decoration.kind else {
                return nil
            }
            return image
        }
        let slot = try #require(prepared.decorations.first { if case .inlineImage = $0.kind { true } else { false } }?.rects.first)
        #expect(images.map(\.source) == [try MxcUri(Self.emoteSource)])
        #expect(images.map(\.alt) == [UserText("a waving cat")])
        #expect(images.map(\.kind) == [.customEmote(title: UserText("cat_wave"))])
        #expect(images.map(\.tooltip) == [UserText("cat_wave")])
        #expect(abs(slot.height - line) < 0.01)
        #expect(abs(slot.width - line) < 0.01)
    }

    /// A picture's tooltip is its alt text, an emote without a title also shows its alt text, and an image with
    /// neither has no tooltip.
    @Test func pictureAndUntitledEmoteTooltipsAreTheirAltText() throws {
        // Arrange
        let html = Self.mixedHTML

        // Act
        let prepared = TextLayoutEngine.preparedText(for: try LayoutFixtures.request(html: html))

        // Assert
        let images = prepared.decorations.compactMap { decoration -> InlineImage? in
            guard case .inlineImage(let image) = decoration.kind else {
                return nil
            }
            return image
        }
        #expect(images.map(\.source.rawValue) == Self.mixedSources)
        #expect(images.map(\.tooltip) == [UserText("a photo"), UserText("party"), nil])
    }
}
