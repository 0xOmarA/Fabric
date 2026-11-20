import AppKit
import FabricComponents
import Foundation
import Testing

/// The passive date pill in each placement, two viewport widths and four appearances.
/// The divider owns its accessible name. Button, loading and failure states do not apply.
@MainActor
struct DatePillTests {
    /// Conversation and open-thread viewport widths.
    nonisolated static let widths: [CGFloat] = [901, 360]

    /// Asserts the production view's centre, rule, title and chevron spacing independently of its metric values.
    @Test(arguments: ComponentGalleryAppearance.allCases, widths)
    func dividerAndStickyShareTheMeasuredCapsule(appearance: ComponentGalleryAppearance, width: CGFloat) throws {
        // Arrange
        let view = Self.pill(appearance)
        let size = CGSize(width: width, height: 41)
        view.frame.size = size
        view.userInterfaceLayoutDirection = .rightToLeft

        // Act
        let divider = view.divider(label: "Tuesday")
        let pill = try #require(divider.pill)
        let dividerBitmap = try Self.render(view, showing: divider, size: size, appearance: appearance)
        let inline = view.presentation
        let stickyBitmap = try Self.render(view, showing: .sticky(pill), size: size, appearance: appearance)
        let sticky = view.presentation
        let hit = view.hitTest(CGPoint(x: pill.frame.midX, y: pill.frame.midY))

        // Assert
        #expect(view.metrics.rule(width: width) == CGRect(x: 0, y: 20, width: width, height: 1))
        #expect(pill.frame.height == 24 && pill.frame.midY == 20.5)
        #expect(abs(pill.frame.midX - width / 2) <= 0.5)
        #expect(pill.labelFrame.maxX == pill.frame.maxX - 15)
        #expect(pill.chevronFrame.minX == pill.frame.minX + 10 && pill.chevronFrame.width == 7)
        #expect(pill.chevronFrame.maxX == pill.labelFrame.minX - 7)
        #expect(inline == .divider(rule: CGRect(x: 0, y: 20, width: width, height: 1), pill: pill) && sticky == .sticky(pill))
        let ruleY = dividerBitmap.pixelsHigh / 2
        let rulePixel = try Self.pixel(in: dividerBitmap, x: 2, y: ruleY)
        let noRulePixel = try Self.pixel(in: stickyBitmap, x: 2, y: ruleY)
        #expect(rulePixel != noRulePixel)
        #expect(view.label == "Tuesday" && view.clipsToBounds)
        #expect(!view.isAccessibilityElement() && hit == nil)
    }

    /// A new divider must push the pill out of its old day. Hiding it must clear its label while a divider can keep its rule.
    @Test(arguments: ComponentGalleryAppearance.allCases, widths)
    func departingPillClipsAndClears(appearance: ComponentGalleryAppearance, width: CGFloat) throws {
        // Arrange
        let view = Self.pill(appearance)
        let size = CGSize(width: width, height: 41)
        view.frame.size = size
        let top = try #require(view.metrics.stickyTop(separatorTop: 0, nextSeparatorTop: 103.5, viewportTop: 100))
        let layout = view.measure(label: "Wednesday", top: top)

        // Act
        _ = try Self.render(view, showing: .sticky(layout), size: size, appearance: appearance)
        let visible = layout.frame.intersection(view.bounds)
        let clipped = view.clipsToBounds
        _ = try Self.render(view, showing: view.divider(label: nil), size: size, appearance: appearance)
        let ruleOnly = (showing: !view.isHidden, label: view.label)
        _ = try Self.render(view, showing: .hidden, size: size, appearance: appearance)

        // Assert
        #expect(clipped && visible.height == 3.5)
        #expect(view.metrics.stickyTop(separatorTop: 0, nextSeparatorTop: 100, viewportTop: 100) == nil)
        #expect(ruleOnly.showing && ruleOnly.label == nil)
        #expect(view.isHidden && view.label == nil && view.presentation.pill == nil)
    }

    /// Clearance is tested at the pill's edge, 8.5 pt inside the 41 pt divider.
    @Test func inlineClearanceUsesThePillEdge() {
        // Arrange
        let metrics = DatePillMetrics(dividerHeight: 41, pillHeight: 24)
        let viewportTop: CGFloat = 127
        let cover: CGFloat = 28

        // Act
        let clipped = metrics.inlineClearsCover(separatorTop: 146, viewportTop: viewportTop, cover: cover)
        let clear = metrics.inlineClearsCover(separatorTop: 146.5, viewportTop: viewportTop, cover: cover)

        // Assert
        #expect(!clipped && clear)
    }

    /// A pill using independent design measurements and a high-contrast fixture without a shadow.
    static func pill(_ appearance: ComponentGalleryAppearance) -> DatePillView {
        let chevron = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?.withSymbolConfiguration(
            NSImage.SymbolConfiguration(pointSize: 7, weight: .semibold, scale: .medium))
        return DatePillView(
            metrics: DatePillMetrics(dividerHeight: 41, pillHeight: 24),
            font: .systemFont(ofSize: 13, weight: .bold),
            chevron: chevron
        ) { _ in
            let shadow = DatePillShadow(offset: CGSize(width: 0, height: -1), blur: 2, colour: .black.withAlphaComponent(0.1))
            return DatePillPalette(
                ink: .labelColor, fill: .windowBackgroundColor, edge: .separatorColor,
                shadow: appearance.increasedContrast ? nil : shadow)
        }
    }

    /// Reads a four-byte pixel from the gallery's bitmap without colour-space conversion.
    static func pixel(in bitmap: NSBitmapImageRep, x: Int, y: Int) throws -> Data {
        let image = try #require(bitmap.cgImage)
        let data = try #require(image.dataProvider?.data as Data?)
        try #require(image.bitsPerPixel == 32)
        let start = y * image.bytesPerRow + x * 4
        let end = start + 4
        try #require(end <= data.count)
        return data[start..<end]
    }

    /// Renders the selected presentation using the same view that changes state.
    static func render(
        _ view: DatePillView, showing presentation: DatePillPresentation, size: CGSize, appearance: ComponentGalleryAppearance
    ) throws -> NSBitmapImageRep {
        let bitmap = ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            let host = NSView(frame: CGRect(origin: .zero, size: size))
            host.addSubview(view)
            view.show(presentation)
            return host
        }
        return try #require(bitmap)
    }
}
