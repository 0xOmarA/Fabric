import AppKit
import FabricComponents
import FabricCore
import FabricTestViews
import Testing

/// The same neutral card outline and selection ink used by Mentions and Threads.
@MainActor
struct ActivityCardGalleryTests {
    /// Widths for collapsed, usual and wide list panes.
    nonisolated static let widths: [CGFloat] = [142, 260, 460]

    /// An inset error, square corners, a missing keyboard outline, or a hover wash over selection fails here.
    @Test(arguments: ActivityCardGalleryTests.widths, ComponentGalleryAppearance.allCases)
    func mentionSelectionRetainsTheNeutralGutterAndFocusEdge(width: CGFloat, appearance: ComponentGalleryAppearance) throws {
        let bounds = CGRect(x: 0, y: 0, width: width, height: ActivityCardGeometry.mentionHeight)
        let card = ActivityCardGeometry.mention(in: bounds).card
        let field = ActivityCardField(fill: Self.colour(30))
        let surface = ActivityCardSurface(palette: Self.palette(appearance))
        let samples: [(hover: Bool, selected: Bool, focus: Bool, fill: UInt8)] = [
            (false, false, false, 30),
            (true, false, false, 110),
            (true, true, false, 140),
            (true, true, true, 140),
        ]
        field.addSubview(surface)
        surface.frame = card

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

        #expect(card.width == width - 16 && card.height == bounds.height - 6)
        for (sample, pixels) in zip(samples, renders) {
            #expect(pixels.outside == 30)
            #expect(pixels.corner == 30)
            #expect(pixels.middle == sample.fill)
            #expect(pixels.focus == (sample.focus ? 220 : sample.fill))
        }
    }

    /// Time and sender share the first line. The excerpt gets the full width below both.
    @Test(arguments: ActivityCardGalleryTests.widths)
    func mentionKeepsTextAndPortraitWithinItsCard(width: CGFloat) {
        let bounds = CGRect(x: 0, y: 0, width: width, height: ActivityCardGeometry.mentionHeight)

        let frames = ActivityCardGeometry.mention(in: bounds, timeWidth: 62)

        #expect(frames.sender.width > 0 && frames.sender.maxX < frames.context.minX)
        #expect(frames.context.maxY == frames.sender.maxY)
        #expect(frames.preview.maxX == frames.context.maxX && frames.preview.minX == frames.sender.minX)
        #expect(frames.portrait.width == 28 && frames.portrait.height == 28)
        #expect(frames.portrait.maxX + 8 == frames.sender.minX)
        #expect(frames.sender.maxY + 2 == frames.preview.minY)
        #expect(frames.card.maxY - frames.preview.maxY == frames.portrait.minY - frames.card.minY)
        #expect(frames.card.maxX - frames.preview.maxX == 12)
    }

    /// An unread band cannot replace the card's border or tint the message above it.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func threadTintLeavesItsBorderAndEarlierMessageIntact(appearance: ComponentGalleryAppearance) throws {
        let size = CGSize(width: 260, height: 154)
        let view = ThreadPaint(palette: Self.palette(appearance))

        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in view })
        let image = try #require(bitmap.cgImage)

        #expect(try Self.red(image, at: CGPoint(x: 130, y: 38)) == 160)
        #expect(try Self.red(image, at: CGPoint(x: 130, y: 110)) == Self.rest(appearance))
        #expect(try Self.red(image, at: CGPoint(x: 0, y: 38)) == 70)
    }

    /// An unread row uses the measured picture slot and focus edge in every appearance.
    @Test(arguments: ActivityCardGalleryTests.widths, ComponentGalleryAppearance.allCases)
    func mountedMentionPaintsItsPictureAndKeyboardEdge(width: CGFloat, appearance: ComponentGalleryAppearance) throws {
        let user = try UserId("@tern:example.org")
        let font = NSFont.systemFont(ofSize: 13)
        let style = ActivityMentionCard.Style(
            contextFont: font, senderFont: font, excerptFont: font,
            contextInk: .black, senderInk: .black, excerptInk: .black, palette: Self.palette(appearance))
        let card = ActivityMentionCard { _, _ in style }
        let photoBitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 20, height: 20), appearance: .light) { _ in
            ActivityCardField(fill: Self.colour(240))
        })
        let photo = try #require(photoBitmap.cgImage)
        card.show(time: "09:00", sender: "Tern", excerpt: "A message for the new tide.", picture: .photo(user, photo)) { true }
        card.isSelected = true
        card.isEmphasized = true
        let size = CGSize(width: width, height: ActivityCardGeometry.mentionHeight)
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in card })
        let image = try #require(bitmap.cgImage)

        #expect(card.portrait.frame == CGRect(x: 20, y: 10, width: 28, height: 28))
        let centre = CGPoint(x: card.portrait.frame.midX, y: size.height - card.portrait.frame.midY)
        #expect(try Self.red(image, at: centre) == 240)
        #expect(try Self.red(image, at: CGPoint(x: 9.5, y: 48)) == 220)
        #expect(card.spokenLabel == "Tern, 09:00, A message for the new tide.")
        #expect(!card.portrait.isAccessibilityElement())
    }

    /// A grouped card paints its span with the same entry point the real table uses.
    private final class ThreadPaint: ProgrammaticView {
        /// The injected fixture's roles.
        private let palette: ActivityCard.Palette

        /// Draws an offscreen group including an unread band.
        init(palette: ActivityCard.Palette) {
            self.palette = palette
            super.init(frame: .zero)
        }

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
