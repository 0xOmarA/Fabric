import AppKit
import FabricComponents
import FabricCore
import Testing

/// The same neutral card outline and selection ink used by Mentions and Threads.
@MainActor
struct ActivityCardGalleryTests {
    /// Widths for collapsed, usual and wide list panes.
    nonisolated static let widths: [CGFloat] = [142, 260, 460]

    /// An inset error, square corners, a missing keyboard outline, or a hover wash over selection fails here.
    @Test(arguments: ActivityCardGalleryTests.widths, ComponentGalleryAppearance.allCases)
    func mentionSelectionRetainsTheNeutralGutterAndFocusEdge(width: CGFloat, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: width, height: ActivityCardGeometry.mentionHeight)
        let card = ActivityCardGeometry.mention(in: bounds).card
        let field = ActivityCardField(fill: Self.colour(30))
        let surface = ActivityCardSurface(palette: Self.palette(appearance))
        let samples: [(hover: Bool, selected: Bool, focus: Bool, fill: UInt8)] = [
            (false, false, false, Self.rest(appearance)),
            (true, false, false, 110),
            (true, true, false, 140),
            (true, true, true, 140),
        ]
        field.addSubview(surface)
        surface.frame = card

        // Act
        let renders = try samples.map { sample in
            surface.showHover(sample.hover)
            surface.showSelection(sample.selected, emphasized: sample.focus)
            let bitmap = try #require(ComponentGallery.bitmap(size: bounds.size, appearance: appearance) { _ in field })
            let image = try #require(bitmap.cgImage)
            return (
                outside: try Self.red(image, at: CGPoint(x: 4, y: bounds.midY)),
                corner: try Self.red(image, at: CGPoint(x: 8, y: 3)),
                middle: try Self.red(image, at: CGPoint(x: bounds.midX, y: bounds.midY)),
                focus: try Self.red(image, at: CGPoint(x: 9.5, y: bounds.midY))
            )
        }

        // Assert
        #expect(card.width == width - 16 && card.height == bounds.height - 6)
        for (sample, pixels) in zip(samples, renders) {
            #expect(pixels.outside == 30)
            #expect(pixels.corner == 30)
            #expect(pixels.middle == sample.fill)
            #expect(pixels.focus == (sample.focus ? 220 : sample.fill))
        }
    }

    /// Context, sender and preview retain their own frames as the row compresses. The former sidebar pitch fails.
    @Test(arguments: ActivityCardGalleryTests.widths)
    func mentionKeepsTextAndPortraitWithinItsCard(width: CGFloat) {
        // Arrange
        let bounds = CGRect(x: 0, y: 0, width: width, height: ActivityCardGeometry.mentionHeight)

        // Act
        let frames = ActivityCardGeometry.mention(in: bounds)

        // Assert
        #expect(bounds.height == 99)
        #expect(frames.context.maxY < frames.sender.minY)
        #expect(frames.portrait.width == 28 && frames.portrait.height == 28)
        #expect(frames.portrait.maxX + 8 == frames.sender.minX)
        #expect(frames.sender.maxY + 2 == frames.preview.minY)
        #expect(frames.card.maxY - frames.preview.maxY == 8)
        #expect(frames.card.maxX - frames.preview.maxX == 12)
    }

    /// An unread band cannot replace the card's border or tint the message above it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func threadTintLeavesItsBorderAndEarlierMessageIntact(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let size = CGSize(width: 260, height: 154)
        let view = ThreadPaint(palette: Self.palette(appearance))

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let image = try #require(bitmap.cgImage)

        // Assert
        #expect(try Self.red(image, at: CGPoint(x: 130, y: 38)) == 160)
        #expect(try Self.red(image, at: CGPoint(x: 130, y: 110)) == Self.rest(appearance))
        #expect(try Self.red(image, at: CGPoint(x: 0, y: 38)) == 70)
    }

    /// The full Mentions view uses the kit's measured picture slot and focused card in every appearance.
    @Test(arguments: ActivityCardGalleryTests.widths, ComponentGalleryAppearance.allCases)
    func mountedMentionPaintsItsPictureAndKeyboardEdge(width: CGFloat, appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let event = try EventId("$mounted:example.org")
        let user = try UserId("@tern:example.org")
        let portrait = PersonPictureView(size: .avatar(28))
        let font = NSFont.systemFont(ofSize: 13)
        let style = ActivityMentionCard.Style(
            contextFont: font, senderFont: font, excerptFont: font,
            contextInk: .black, senderInk: .black, excerptInk: .black, palette: Self.palette(appearance))
        let card = ActivityMentionCard(style: style, portrait: portrait) { portrait.show($0) }
        let photoBitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 20, height: 20), appearance: .light) { _ in
            ActivityCardField(fill: Self.colour(240))
        })
        let photo = try #require(photoBitmap.cgImage)
        let content = ActivityMentionCard.Content(
            event: event, address: nil, context: "Landing · 09:00", sender: "Tern",
            excerpt: "A message for the new tide.", picture: .photo(user, photo))

        // Act
        card.show(content) { true }
        card.showSelection(true, emphasized: true)
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: width, height: 99), appearance: appearance) { _ in card })
        let image = try #require(bitmap.cgImage)

        // Assert
        #expect(portrait.frame == CGRect(x: 20, y: 34, width: 28, height: 28))
        #expect(try Self.red(image, at: CGPoint(x: 34, y: 51)) == 240)
        #expect(try Self.red(image, at: CGPoint(x: 9.5, y: 48)) == 220)
        #expect(card.spokenLabel == "Tern, Landing · 09:00, A message for the new tide.")
        #expect(!portrait.isAccessibilityElement())
    }

    /// A stale delivery for the same address cannot change the newly reused event or its accessible open action.
    @Test func reusedMentionCardKeepsTheCurrentEventAndPortrait() throws {
        // Arrange
        let previous = try EventId("$old:example.org")
        let current = try EventId("$new:example.org")
        let address = try MxcUri("mxc://example.org/picture")
        let user = try UserId("@tern:example.org")
        let portrait = PersonPictureView(size: .avatar(28))
        let font = NSFont.systemFont(ofSize: 13)
        let style = ActivityMentionCard.Style(
            contextFont: font, senderFont: font, excerptFont: font,
            contextInk: .black, senderInk: .black, excerptInk: .black, palette: Self.palette(.light))
        let card = ActivityMentionCard(style: style, portrait: portrait) { portrait.show($0) }
        let old = ActivityMentionCard.Content(event: previous, address: address, context: "Jetty", sender: "Gull", excerpt: "Old", picture: .unknown)
        let next = ActivityMentionCard.Content(
            event: current, address: address, context: "Landing", sender: "Tern", excerpt: "New", picture: .generated(user))
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 20, height: 20), appearance: .light) { _ in
            ActivityCardField(fill: .red)
        })
        let image = try #require(bitmap.cgImage)
        var opened: EventId?

        // Act
        card.show(old) {
            opened = previous
            return true
        }
        card.reset()
        let opensWhileEmpty = card.activate()
        card.show(next) {
            opened = current
            return true
        }
        card.showPhoto(image, for: previous, address: address)
        let stale = card.picture.pixels
        card.showPhoto(image, for: current, address: address)
        let activated = card.activate()

        // Assert
        #expect(!opensWhileEmpty)
        #expect(stale == nil)
        #expect(card.picture.pixels === image)
        #expect(card.picture.user == user)
        #expect(card.spokenLabel == "Tern, Landing, New")
        #expect(activated && opened == current)
    }

    /// A grouped card paints its span with the same entry point the real table uses.
    private final class ThreadPaint: NSView {
        /// The injected fixture's roles.
        private let palette: ActivityCard.Palette

        /// Draws an offscreen group including an unread band.
        init(palette: ActivityCard.Palette) {
            self.palette = palette
            super.init(frame: .zero)
        }

        /// The fixture creates the view in code.
        required init?(coder: NSCoder) { nil }

        /// A band about a quarter of the way up an ordinary AppKit view.
        override func draw(_ dirtyRect: NSRect) {
            ActivityCard.draw(in: bounds, state: .rest, palette: palette, unreadBands: [CGRect(x: 0, y: 28, width: bounds.width, height: 28)])
        }
    }

    /// Fixed pixels distinguish the four appearances from one another.
    private static func rest(_ appearance: ComponentGalleryAppearance) -> UInt8 {
        switch appearance {
        case .light: 190
        case .dark: 60
        case .increasedLight: 250
        case .increasedDark: 15
        }
    }

    /// Test colours are deliberately distinct from each other.
    private static func palette(_ appearance: ComponentGalleryAppearance) -> ActivityCard.Palette {
        ActivityCard.Palette(fill: colour(rest(appearance)), border: colour(70), hover: colour(110),
                             selection: colour(140), focus: colour(220), unread: colour(160))
    }

    /// Converts an independently specified sRGB byte into ink.
    private static func colour(_ red: UInt8) -> NSColor {
        NSColor(srgbRed: CGFloat(red) / 255, green: 0, blue: 0, alpha: 1)
    }

    /// Reads a pixel in bottom-up AppKit coordinates from the gallery's tagged bitmap.
    private static func red(_ image: CGImage, at point: CGPoint) throws -> UInt8 {
        let data = try #require(image.dataProvider?.data as Data?)
        let x = Int(point.x * 2)
        let row = image.height - 1 - Int(point.y * 2)
        let offset = row * image.bytesPerRow + x * 4
        return data[offset]
    }
}
