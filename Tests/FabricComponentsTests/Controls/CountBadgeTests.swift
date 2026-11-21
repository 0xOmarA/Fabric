import AppKit
import FabricComponents
import Foundation
import Testing

/// The offscreen matrix covers every count badge placement and its applicable row states.
@MainActor
struct CountBadgeTests {
    /// Rest and hover share the same colour pair. A key selection and a receded selection have their own pairs.
    enum Selection: CaseIterable, Sendable {
        /// Resting or hovered row.
        case ordinary
        /// The selected row, with the window key.
        case selected
        /// The selected row, with the window inactive.
        case receded

        /// The sample colours, which let the test catch an unchanged or inverted palette.
        @MainActor
        var colours: CountBadgeColours {
            switch self {
            case .ordinary: CountBadgeColours(fill: .blue, ink: .white)
            case .selected: CountBadgeColours(fill: .white, ink: .blue)
            case .receded: CountBadgeColours(fill: .magenta, ink: .black)
            }
        }

        /// A channel that is full strength in the row's background.
        var brightChannels: [Int] {
            switch self {
            case .ordinary: [2]
            case .selected: [0, 1, 2]
            case .receded: [0, 2]
            }
        }
    }

    /// A missing capsule, a badge sized like another placement, or a stale selected palette changes the render.
    @Test(arguments: ComponentGalleryAppearance.allCases, Selection.allCases)
    func badgesKeepTheirMeasuredSizesAndPalette(appearance: ComponentGalleryAppearance, selection: Selection) throws {
        // Arrange
        let placements: [(CountBadgeStyle, CGSize)] = [
            (.notification(height: 16, minimumWidth: 22, padding: 5.5), CGSize(width: 22, height: 16)),
            (.notification(height: 18, minimumWidth: 25, padding: 5.5), CGSize(width: 25, height: 18)),
            (.notification(height: 20, minimumWidth: 28, padding: 5.5), CGSize(width: 28, height: 20)),
            (.notification(height: 17, minimumWidth: 17, padding: 5), CGSize(width: 17, height: 17)),
            (.iconOnly, CGSize(width: 14, height: 14)),
            (.settingsDot, CGSize(width: 8, height: 8)),
        ]
        let glyph = CountBadgeGlyph(image: NSImage(size: CGSize(width: 5, height: 5)), ink: CGRect(x: 0, y: 0, width: 5, height: 5))

        // Act
        let samples = try placements.map { style, expected in
            let badge = CountBadgeView(style: style) { _ in selection.colours }
            let digits = CountBadgeText("1", font: .systemFont(ofSize: 11, weight: .bold))
            badge.show(style: style, digits: digits, glyph: style == .iconOnly ? glyph : nil)
            let size = badge.fittingSize
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in badge })
            let left = try Self.pixel(bitmap, x: 4, y: bitmap.pixelsHigh / 2)
            let corner = try Self.pixel(bitmap, x: 0, y: 0)
            return (size, expected, left, corner, badge)
        }

        // Assert
        for (size, expected, left, corner, badge) in samples {
            #expect(size == expected)
            #expect(left.last == 255 && (0..<3).allSatisfy { abs(Int(left[$0]) - (selection.brightChannels.contains($0) ? 255 : 0)) <= 3 })
            #expect(corner.last == 0)
            #expect(!badge.isAccessibilityElement())
            #expect(badge.hitTest(.zero) == nil)
        }
    }

    /// The narrow digit's actual ink stays centred. Reuse clears the digits when a dot or no mark replaces them.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func settingsDigitUsesItsVisibleInkAndClearsOnReuse(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let style = CountBadgeStyle.settingsCount
        let badge = CountBadgeView(style: style) { _ in CountBadgeColours(fill: .blue, ink: .white) }
        let font = NSFont.systemFont(ofSize: 11, weight: .bold)
        let digit = CountBadgeText("1", font: font)
        let many = CountBadgeText("1234", font: font)

        // Act
        badge.show(style: style, digits: digit)
        let singleSize = badge.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: singleSize, appearance: appearance) { _ in badge })
        let columns = try (0..<bitmap.pixelsWide).filter { x in
            try (0..<bitmap.pixelsHigh).contains { y in
                let pixel = try Self.pixel(bitmap, x: x, y: y)
                return pixel.first == 255 && pixel.last == 255
            }
        }
        let first = try #require(columns.first)
        let last = try #require(columns.last)
        badge.show(style: style, digits: many)
        let manySize = badge.fittingSize
        badge.show(style: .settingsDot)
        let dot = (badge.fittingSize, badge.digitsLabel.stringValue, badge.isHidden)
        badge.show(style: .hidden)

        // Assert
        #expect(singleSize.height == 18 && manySize.width > singleSize.width)
        #expect(abs(Double(first + last + 1) / 2 - Double(bitmap.pixelsWide) / 2) <= 1)
        #expect(dot.0 == CGSize(width: 8, height: 8) && dot.1.isEmpty && !dot.2)
        #expect(badge.fittingSize == .zero && badge.isHidden)
    }

    /// The mention symbol's visible ink and its digits stay centred together with a 1.5 pt gap.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func mentionGapUsesTheInkRatherThanTheImageFrame(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let style = CountBadgeStyle.notification(height: 18, minimumWidth: 25, padding: 5.5)
        let badge = CountBadgeView(style: style) { _ in CountBadgeColours(fill: .blue, ink: .white) }
        let image = NSImage(size: CGSize(width: 12, height: 10))
        let glyph = CountBadgeGlyph(image: image, ink: CGRect(x: 2, y: 1, width: 8, height: 8))
        let digits = CountBadgeText("99+", font: .systemFont(ofSize: 11, weight: .bold))

        // Act
        badge.show(style: style, digits: digits, glyph: glyph)
        let size = badge.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in badge })
        let ink = try #require(badge.glyphFrame)
        let text = try #require(badge.digitFrame)

        // Assert
        #expect(bitmap.pixelsHigh == 36 && size.width > 25)
        #expect(text.minX - ink.maxX == 1.5)
        #expect(abs((text.maxX + ink.minX) / 2 - size.width / 2) < 0.01)
        #expect(ink.minX >= 5.5 && size.width - text.maxX >= 5.5)
    }

    /// Reusing a mention badge as a plain count or dot leaves no vibrant image view in the row.
    @Test func onlyVisibleGlyphsJoinTheBadgeHierarchy() {
        // Arrange
        let badge = CountBadgeView(style: .hidden) { _ in CountBadgeColours(fill: .blue, ink: .white) }
        let image = NSImage(size: CGSize(width: 8, height: 8))
        let glyph = CountBadgeGlyph(image: image, ink: CGRect(origin: .zero, size: image.size))
        let digits = CountBadgeText("4", font: .systemFont(ofSize: 11))

        // Act
        let initiallyDetached = !badge.subviews.contains { $0 === badge.symbol }
        badge.show(style: .iconOnly, glyph: glyph)
        let attached = badge.subviews.contains { $0 === badge.symbol } && !badge.symbol.isHidden
        badge.show(style: .settingsCount, digits: digits)
        let plainCountDetached = !badge.subviews.contains { $0 === badge.symbol } && badge.symbol.image == nil
        badge.show(style: .settingsDot)

        // Assert
        #expect(initiallyDetached && attached && plainCountDetached)
        #expect(!badge.subviews.contains { $0 === badge.symbol } && badge.symbol.isHidden)
        #expect(badge.fittingSize == CGSize(width: 8, height: 8) && !badge.isHidden)
    }

    /// A visible invitation keeps three square corners and clears its passive mark when the invite ends.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func callInvitationRoundsOnlyItsBottomRightCorner(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let badge = CountBadgeView(style: .hidden) { _ in CountBadgeColours(fill: .blue, ink: .white) }
        let image = NSImage(size: CGSize(width: 8, height: 6))
        let glyph = CountBadgeGlyph(image: image, ink: CGRect(origin: .zero, size: image.size))

        // Act
        badge.show(style: .callInvitation, glyph: glyph)
        let size = badge.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in badge })
        let topRight = try Self.pixel(bitmap, x: bitmap.pixelsWide - 2, y: 1)
        let bottomRight = try Self.pixel(bitmap, x: bitmap.pixelsWide - 2, y: bitmap.pixelsHigh - 2)
        let bottomLeft = try Self.pixel(bitmap, x: 1, y: bitmap.pixelsHigh - 2)
        let symbolSlot = badge.symbol.frame
        let glyphInk = badge.glyphFrame
        let passive = !badge.isAccessibilityElement() && badge.hitTest(.zero) == nil
        badge.show(style: .hidden)

        // Assert
        #expect(size == CGSize(width: 26, height: 26))
        #expect(topRight == [0, 0, 255, 255] && bottomLeft == topRight && bottomRight.last == 0)
        #expect(symbolSlot == CGRect(origin: .zero, size: size))
        #expect(glyphInk == CGRect(x: 9, y: 10, width: 8, height: 6))
        #expect(passive && badge.isHidden && !badge.subviews.contains { $0 === badge.symbol })
    }

    /// A long call status stays inside its capsule and owns its spoken name until it becomes passive.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func callStatusTruncatesAndAnnouncesTheFullTitle(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let badge = CountBadgeView(style: .callStatus) { _ in CountBadgeColours(fill: .blue, ink: .white) }
        let title = "A call status too wide to show"
        let text = CountBadgeText(title, font: .systemFont(ofSize: 12))
        let assigned = CGSize(width: 82, height: 24)

        // Act
        badge.show(style: .callStatus, digits: text)
        let natural = badge.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: assigned, appearance: appearance) { _ in badge })
        let top = try Self.pixel(bitmap, x: bitmap.pixelsWide / 2, y: 1)
        let left = try Self.pixel(bitmap, x: 0, y: 0)
        let textFrame = badge.digitsLabel.frame
        let lineBreak = badge.digitsLabel.lineBreakMode
        let spoken = (badge.isAccessibilityElement(), badge.accessibilityRole(), badge.accessibilityLabel())
        badge.show(style: .settingsDot)

        // Assert
        #expect(natural.height == 24 && natural.width > assigned.width)
        #expect(textFrame.minX == 10 && textFrame.maxX == 72 && lineBreak == .byTruncatingTail)
        #expect(top == [0, 0, 255, 255] && left.last == 0)
        #expect(spoken.0 && spoken.1 == .staticText && spoken.2 == title)
        #expect(!badge.isAccessibilityElement() && badge.accessibilityLabel() == nil)
    }

    /// Reads one RGBA pixel without using AppKit's colour-profile conversion.
    private static func pixel(_ bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> [UInt8] {
        let image = try #require(bitmap.cgImage)
        try #require(image.bitsPerPixel == 32 && image.bitsPerComponent == 8 && image.alphaInfo == .premultipliedLast)
        let data = try #require(image.dataProvider?.data as Data?)
        let offset = y * image.bytesPerRow + x * 4
        try #require(offset >= 0 && offset + 4 <= data.count)
        return Array(data[offset..<(offset + 4)])
    }
}
