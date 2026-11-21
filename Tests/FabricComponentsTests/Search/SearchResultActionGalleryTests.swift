import AppKit
import FabricComponents
import Testing

/// C64 result actions keep the text visible and appoint one native action target.
@MainActor
struct SearchResultActionGalleryTests {
    /// A pointer hold can be cancelled, including when an updated result changes the link under it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func aLinkOpensOnlyOnReleaseInsideTheOriginalText(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let text = SearchLinkTextView()
        let words = NSAttributedString(
            string: "Open conversation", attributes: [.font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor.linkColor])
        let range = NSRange(location: 0, length: words.length)
        text.show(words, links: [SearchTextLink(range: range, link: "example.org/one")])
        text.frame = CGRect(x: 12, y: 8, width: 180, height: 24)
        let run = try #require(text.rects(of: range).first)
        let point = CGPoint(x: run.midX, y: run.midY)
        var opened: [String] = []
        text.followed = { opened.append($0) }

        // Act
        text.beginPress(at: point)
        let held = opened
        text.endPress(at: CGPoint(x: run.maxX + 1, y: run.midY))
        let cancelled = opened
        text.beginPress(at: point)
        text.show(words, links: [SearchTextLink(range: range, link: "example.org/two")])
        text.endPress(at: point)
        let updated = opened
        text.beginPress(at: point)
        text.endPress(at: point)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 360, height: 62), appearance: appearance) { _ in
            let gallery = NSView()
            gallery.wantsLayer = true
            let dark = appearance == .dark || appearance == .increasedDark
            gallery.layer?.backgroundColor = (dark ? NSColor(srgbRed: 0.14, green: 0.15, blue: 0.17, alpha: 1) : .white).cgColor
            let sort = SearchResultLinkButton(
                metrics: .init(height: 17, disclosureGap: 5, disclosureWidth: 9),
                font: { .systemFont(ofSize: $0, weight: .semibold) }, ink: { _ in .linkColor },
                marker: { colour in
                    NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
                        .withSymbolConfiguration(.init(pointSize: 9, weight: .semibold))?
                        .withSymbolConfiguration(.init(paletteColors: [colour]))
                })
            sort.spokenName = "Sorted by"
            sort.show("Most recent", size: 12.5, chevron: true)
            sort.frame = CGRect(origin: CGPoint(x: 12, y: 36), size: sort.intrinsicContentSize)
            gallery.addSubview(sort)
            gallery.addSubview(text)
            return gallery
        })
        try FrameGalleryPicture.write(bitmap, named: "search-result-link-actions-\(appearance)")

        // Assert
        #expect(held.isEmpty && cancelled.isEmpty && updated.isEmpty)
        #expect(opened == ["example.org/two"])
        #expect(run.width > 80)
        #expect(bitmap.pixelsWide == 720)
    }

    /// The shared secondary outline takes both measured paddings around a refreshed title.
    @Test func theRetryTitleFitsItsOutlineAfterItChanges() {
        // Arrange
        let button = ContentButtonView(.title("", .systemFont(ofSize: 13, weight: .semibold)), metrics: .init(height: 28, radius: 6, padding: 12, outlineWidth: 1)) {
            _, _, _ in ContentButtonColours(fill: nil, ink: .labelColor, edge: .separatorColor)
        }

        // Act
        button.title = "Try again"
        button.setColours { _, _, _ in ContentButtonColours(fill: nil, ink: .labelColor, edge: .separatorColor) }
        let measure = button.intrinsicContentSize
        button.setFrameSize(measure)

        // Assert
        #expect(button.title == "Try again")
        #expect(button.bounds.width >= button.attributedTitle.size().width + 24)
        #expect(button.bounds.height == 28)
    }

    /// A measured two-line hint leaves only the prescribed space above its outlined action.
    @Test func theEmptyHintAndActionFitTheirText() throws {
        // Arrange
        let paragraph = NSMutableParagraphStyle()
        paragraph.minimumLineHeight = 22
        paragraph.maximumLineHeight = 22
        let text = ContentStateView.styledText(
            "Try different keywords or\nclear the active filters.",
            attributes: [.font: NSFont.systemFont(ofSize: 15), .foregroundColor: NSColor.textColor, .paragraphStyle: paragraph], alignment: .center)
        let hint = ContentStateView.makeLabel(text, lines: 3)
        let outline = CAShapeLayer()
        let clear = ContentButtonView(
            .title("Clear Filters", .systemFont(ofSize: 13, weight: .semibold)), metrics: .init(height: 28, radius: 6, padding: 12, outlineWidth: 1),
            edgeLayer: outline, placeEdge: { bounds, metrics, colour in
                let frame = bounds.insetBy(dx: 0.5, dy: 0.5)
                outline.path = NSBezierPath(roundedRect: frame, xRadius: metrics.radius, yRadius: metrics.radius).cgPath
                outline.lineWidth = metrics.outlineWidth
                outline.fillColor = nil
                outline.strokeColor = colour
            }
        ) { _, _, _ in ContentButtonColours(fill: nil, ink: .textColor, edge: .gray) }

        // Act
        let height = hint.sizeThatFits(CGSize(width: 250, height: CGFloat.greatestFiniteMagnitude)).height.rounded(.up)
        let button = clear.intrinsicContentSize
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 250, height: 110), appearance: .light) { _ in
            let gallery = NSView()
            gallery.wantsLayer = true
            gallery.layer?.backgroundColor = NSColor.white.cgColor
            hint.frame = CGRect(x: 0, y: 100 - height, width: 250, height: height)
            clear.frame = CGRect(x: (250 - button.width) / 2, y: hint.frame.minY - 12 - button.height, width: button.width, height: button.height)
            gallery.addSubview(hint)
            gallery.addSubview(clear)
            return gallery
        })
        try FrameGalleryPicture.write(bitmap, named: "search-empty-hint-and-action")

        // Assert
        #expect(height >= 40 && height < 66)
        #expect(hint.frame.minY - clear.frame.maxY == 12)
    }
}
