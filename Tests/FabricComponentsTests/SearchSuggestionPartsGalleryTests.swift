import AppKit
import FabricComponents
import FabricCore
import Testing

/// Renders the parts within the existing suggestion surface.
@MainActor
struct SearchSuggestionPartsGalleryTests {
    /// Covers resting and selected chips, disclosure, notices, a recent search, a message preview and key hints.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func suggestionsInTheirSurface(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 13)
        let palette: @MainActor () -> SearchSuggestionPalette = {
            SearchSuggestionPalette(
                body: .labelColor, name: .labelColor, meta: .secondaryLabelColor, link: .linkColor,
                edge: .separatorColor, tile: .quaternaryLabelColor,
                selection: .selectedContentBackgroundColor, selectedInk: .selectedMenuItemTextColor)
        }
        let chips = SearchSuggestionChipRow(
            chips: [
                SearchSuggestionChip(0, title: "From me", image: NSImage(systemSymbolName: "person.fill", accessibilityDescription: nil),
                                     font: font, symbolOnly: false, palette: palette),
                SearchSuggestionChip(1, title: "More", image: NSImage(systemSymbolName: "plus", accessibilityDescription: nil),
                                     font: font, symbolOnly: true, palette: palette),
            ],
            accessibilityLabel: "Quick filters")
        chips.selected = 0
        let heading = SearchSuggestionHeader(title: "Recent searches", actionTitle: "Clear", font: font, palette: palette)
        let notice = SearchSuggestionNotice(
            title: "Some messages are still being indexed", image: NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: nil),
            font: font, palette: palette)
        let recent = SearchSuggestionRow(
            message: false, portrait: NSView(), removeImage: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil),
            removeTitle: "Remove recent search", titleFont: font, subtitleFont: font, timeFont: font, bodyFont: font, palette: palette)
        recent.show(
            title: NSAttributedString(string: "in:design colour", attributes: [.font: font]), subtitle: "", timestamp: "", excerpt: NSAttributedString(),
            symbol: NSImage(systemSymbolName: "clock", accessibilityDescription: nil), tiled: false, showsPortrait: false,
            inlineSubtitle: false, removable: true, accessibilityKind: "Recent search", accessibilityTitle: "in:design colour")
        recent.selected = true
        let picture = PersonPictureView(size: .avatar(SearchSuggestionRow.messagePortraitSide))
        picture.show(.generated(try UserId("@ari:example.org")))
        let message = SearchSuggestionRow(
            message: true, portrait: picture, removeImage: nil, removeTitle: "", titleFont: font,
            subtitleFont: font, timeFont: font, bodyFont: font, palette: palette)
        message.show(
            title: NSAttributedString(string: "Ari", attributes: [.font: font]), subtitle: "#design", timestamp: "09:41",
            excerpt: NSAttributedString(string: "The two colours are ready to review.", attributes: [.font: font]),
            symbol: nil, tiled: false, showsPortrait: true, inlineSubtitle: false, removable: false,
            accessibilityKind: "Message", accessibilityTitle: "Ari in design at 09:41")
        let document = NSView()
        let width: CGFloat = 560
        let parts: [NSView] = [message, recent, heading, chips, notice]
        var y: CGFloat = 4
        for part in parts {
            part.frame = CGRect(x: 0, y: y, width: width, height: part.frame.height)
            document.addSubview(part)
            y = part.frame.maxY
        }
        document.frame = CGRect(x: 0, y: 0, width: width, height: y + 4)
        let footer = SearchSuggestionFooter(
            hints: [(["↑", "↓"], "Select"), (["↩"], "Open"), (["⇥"], "Complete")], keyFont: font, labelFont: font, palette: palette)
        let surface = SearchSuggestionsSurface(document: document, footer: footer) {
            SearchSuggestionsMaterial(fill: .windowBackgroundColor, edge: .separatorColor, shadow: .shadowColor)
        }
        surface.hasFooter = true

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(
            size: CGSize(width: width, height: surface.fittedHeight(rowsHeight: document.frame.height, typing: true)),
            appearance: appearance
        ) { _ in surface })
        if let directory = ProcessInfo.processInfo.environment["FABRIC_SEARCH_PARTS_GALLERY"] {
            let url = URL(fileURLWithPath: directory).appendingPathComponent("search-parts-\(appearance).png")
            try #require(bitmap.representation(using: .png, properties: [:])).write(to: url)
        }

        // Assert
        #expect(!recent.remove.isHidden)
        #expect(!message.card.isHidden)
        #expect(heading.clearLink?.frame.width ?? 0 > 0)
        #expect(footer.hints == ["↑ ↓ Select", "↩ Open", "⇥ Complete"])
    }
}
