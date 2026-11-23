import AppKit
import FabricComponents
import Testing

/// Samples the neutral sidebar and checks ordinary, unread, secondary, and selected ink against it.
@MainActor
struct DirectMessagesPaletteGalleryTests {
    /// A theme-colored surface or a faint focused, inactive or hovered row fails for its appearance.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func thePaneIsNeutralAndItsRowStatesKeepTheirInk(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let dark = appearance == .dark || appearance == .increasedDark
        let expectedSurface: UInt32 = switch appearance {
        case .light: 0xf6f7f9
        case .dark: 0x20242b
        case .increasedLight: 0xffffff
        case .increasedDark: 0x15181c
        }
        let inks: [(DirectMessagesInk, DirectMessagesInk)] = [
            (.text, .surface), (.unread, .surface), (.metadata, .surface), (.metadata, .hover),
            (.selectedInk, .selected), (.inactiveSelectionInk, .inactiveSelection), (.failure, .surface), (.focus, .surface),
            (.presence, .surface), (.selectedPresence, .selected),
        ]

        // Act
        let bitmap = try #require(ComponentGallery.bitmap(size: CGSize(width: 260, height: 168), appearance: appearance) { _ in
            PalettePlate(dark: dark, increasedContrast: appearance.increasedContrast)
        })
        try FrameGalleryPicture.write(bitmap, named: "direct-messages-palette-\(appearance)")
        let pixel = try GalleryPixels(bitmap).colour(x: 500, y: 20)
        let contrasts = inks.map { ink, fill in
            let a = Self.light(Self.color(ink, dark: dark, appearance: appearance))
            let b = Self.light(Self.color(fill, dark: dark, appearance: appearance))
            return (max(a, b) + 0.05) / (min(a, b) + 0.05)
        }

        // Assert
        #expect(pixel.alphaComponent == 1)
        #expect(abs(pixel.redComponent - CGFloat((expectedSurface >> 16) & 0xff) / 255) <= 1.0 / 255)
        #expect(abs(pixel.greenComponent - CGFloat((expectedSurface >> 8) & 0xff) / 255) <= 1.0 / 255)
        #expect(abs(pixel.blueComponent - CGFloat(expectedSurface & 0xff) / 255) <= 1.0 / 255)
        #expect(contrasts.allSatisfy { $0 >= 4.5 })
    }

    /// Reads the chosen role at the fixture's injected contrast.
    private static func color(_ ink: DirectMessagesInk, dark: Bool, appearance: ComponentGalleryAppearance) -> NSColor {
        DirectMessagesPalette.color(ink, dark: dark, increasedContrast: appearance.increasedContrast)
    }

    /// WCAG relative luminance of an sRGB fixture color.
    private static func light(_ colour: NSColor) -> CGFloat {
        let rgba = colour.usingColorSpace(.sRGB) ?? colour
        /// Converts one sRGB channel to linear light.
        func linear(_ value: CGFloat) -> CGFloat {
            value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return linear(rgba.redComponent) * 0.2126 + linear(rgba.greenComponent) * 0.7152 + linear(rgba.blueComponent) * 0.0722
    }
}

/// Hosts the same CGContext fill as the window sidebar on the offscreen bitmap.
private final class PalettePlate: NSView {
    /// Uses the gallery's explicit dark appearance.
    private let dark: Bool
    /// Uses the gallery's explicit contrast preference.
    private let increasedContrast: Bool

    /// Prepares one opaque palette swatch.
    init(dark: Bool, increasedContrast: Bool) {
        self.dark = dark
        self.increasedContrast = increasedContrast
        super.init(frame: .zero)
    }

    /// The swatch is created by the gallery.
    required init?(coder: NSCoder) { nil }

    /// Fills the entire measured sample with the production palette.
    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        DirectMessagesPalette.drawSurface(in: context, rect: bounds, dark: dark, increasedContrast: increasedContrast)
        let states: [(String, String, DirectMessagesInk, DirectMessagesInk)] = [
            ("Design sync", "Read", .surface, .text),
            ("Release notes", "Unread", .hover, .unread),
            ("Weekend review", "Selected", .selected, .selectedInk),
            ("Project chat", "Inactive", .inactiveSelection, .inactiveSelectionInk),
        ]
        for (index, state) in states.enumerated() {
            let row = CGRect(x: 12, y: 12 + CGFloat(states.count - 1 - index) * 33, width: bounds.width - 24, height: 29)
            DirectMessagesPalette.color(state.2, dark: dark, increasedContrast: increasedContrast).setFill()
            NSBezierPath(roundedRect: row, xRadius: 6, yRadius: 6).fill()
            let ink = DirectMessagesPalette.color(state.3, dark: dark, increasedContrast: increasedContrast)
            (state.0 as NSString).draw(at: CGPoint(x: row.minX + 10, y: row.minY + 7), withAttributes: [
                .font: NSFont.systemFont(ofSize: 13, weight: .semibold), .foregroundColor: ink,
            ])
            (state.1 as NSString).draw(at: CGPoint(x: row.maxX - 65, y: row.minY + 7), withAttributes: [
                .font: NSFont.systemFont(ofSize: 12), .foregroundColor: ink,
            ])
        }
    }
}
