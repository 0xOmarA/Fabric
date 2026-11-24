import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Offscreen section and labeled row geometry at each display appearance.
@MainActor
struct FormSectionGalleryTests {
    /// Empty sections have no footprint. A two-row section adds the heading gap once even with a description.
    @Test(arguments: ComponentGalleryAppearance.allCases, [200.0, 600.0])
    func sectionDoesNotRepeatTheGapBelowTheHeading(appearance: ComponentGalleryAppearance, available: Double) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let width = CGFloat(available)
        let description = Color.primary.frame(width: 100, height: 22)
        let heading = Color.primary.frame(width: 100, height: 20)
        let row = Color.primary.frame(height: 26)
        let plain = FormSection(hasRows: true, description: nil as EmptyView?) {
            heading
        } content: {
            row
            row
        }
        let explained = FormSection(hasRows: true, description: description) {
            heading
        } content: {
            row
            row
        }
        let empty = FormSection(hasRows: false, description: description) {
            heading
        } content: {
            row
            row
        }

        // Act
        let plainFit = Self.size(of: plain, width: width, appearance: native)
        let describedFit = Self.size(of: explained, width: width, appearance: native)
        let emptyFit = Self.size(of: empty, width: width, appearance: native)
        let ruleFit = Self.size(of: FormSectionBreak(ink: .secondary), width: width, appearance: native)
        let gapFit = Self.size(of: FormSectionBreak(), width: width, appearance: native)

        // Assert
        let measuredWidth = min(width, 496)
        #expect(plainFit == CGSize(width: measuredWidth, height: 84))
        #expect(describedFit == CGSize(width: measuredWidth, height: 110))
        #expect(emptyFit == .zero)
        #expect(ruleFit == CGSize(width: measuredWidth, height: 49))
        #expect(gapFit == CGSize(width: 0, height: 24))
    }

    /// An omitted group leaves no rule while two visible sections always have one.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func panesSeparateOnlyVisibleSections(appearance: ComponentGalleryAppearance, second: Bool) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let width: CGFloat = 496
        let stack = FormSectionStack(ink: .secondary) {
            Text("Message Search").frame(height: 40)
            if second { Text("Logs").frame(height: 40) }
        }
        let host = NSHostingController(rootView: stack)
        host.view.appearance = native

        // Act
        let size = host.sizeThatFits(in: CGSize(width: width, height: 600))
        let picture = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in
            FormGalleryBackdrop.show(behind: host.view, appearance: appearance)
            return host.view
        })
        try FrameGalleryPicture.write(picture, named: "settings-section-stack-\(appearance)-\(second)")

        // Assert
        #expect(size.height == (second ? 129 : 40))
        #expect(size.width <= width)
    }

    /// A label consumes space only when the row draws it, and help never changes a control's measured height.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func labelAndHelpReserveTheirMeasuredSpace(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let label = Color.primary.frame(width: 100, height: 20)
        let select = Color.primary.frame(width: 240, height: 36)
        let help = Color.secondary.frame(width: 120, height: 22)
        let value = Color.primary.frame(width: 180, height: 22)

        // Act
        let titled = Self.size(of: LabeledFormRow(style: .select, label: label, help: help) { select }, width: 300, appearance: native)
        let bySection = Self.size(of: LabeledFormRow(style: .select, label: nil as EmptyView?, help: help) { select }, width: 300, appearance: native)
        let withoutHelp = Self.size(of: LabeledFormRow(style: .select, label: nil as EmptyView?, help: nil as EmptyView?) { select }, width: 300, appearance: native)
        let readOnly = Self.size(of: LabeledFormRow(style: .value, label: label, help: nil as EmptyView?) { value }, width: 300, appearance: native)

        // Assert
        #expect(titled == CGSize(width: 240, height: 98))
        #expect(bySection == CGSize(width: 240, height: 72))
        #expect(withoutHelp == CGSize(width: 240, height: 46))
        #expect(readOnly == CGSize(width: 180, height: 54))
    }

    /// Measures the same view a screen would embed.
    private static func size(of content: some View, width: CGFloat, appearance: NSAppearance) -> CGSize {
        let host = NSHostingController(rootView: content)
        host.view.appearance = appearance
        return host.sizeThatFits(in: CGSize(width: width, height: 700))
    }
}
