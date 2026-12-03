import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Settings group geometry in all four appearances.
@MainActor
struct LabeledFormGroupGalleryTests {
    /// A guest can see Message keys alone, and a status plus link keeps both gaps below the Recovery title.
    @Test(arguments: ComponentGalleryAppearance.allCases, [320.0, 496.0, 559.0])
    func groupsKeepTheirMeasureWithOptionalActionsAndHeadings(appearance: ComponentGalleryAppearance, available: Double) throws {
        // Arrange
        let native = try #require(NSAppearance(named: appearance.appearance))
        let title = Color.primary.frame(width: 88, height: 22)
        let status = Color.secondary.frame(width: 180, height: 22)
        let action = Color.primary.frame(width: 70, height: 28)
        let link = Color.secondary.frame(width: 85, height: 22)
        let waiting = LabeledFormGroup { title } content: { status }
        let recovery = LabeledFormGroup { title } content: {
            status
            link
        }
        let transfer = LabeledFormGroup { title } content: { action }

        // Act
        let firstRead = Self.measure(FormGroupList {
            waiting
            transfer
        }, width: available, appearance: native)
        let full = Self.measure(FormGroupList {
            recovery
            transfer
        }, width: available, appearance: native)
        let guest = Self.measure(FormGroupList { transfer }, width: available, appearance: native)

        // Assert
        let width = min(available, 496)
        #expect(firstRead == CGSize(width: width, height: 132))
        #expect(full == CGSize(width: width, height: 158))
        #expect(guest == CGSize(width: width, height: 64))
    }

    /// Measures the same view Settings embeds with concrete content heights.
    private static func measure(_ content: some View, width: CGFloat, appearance: NSAppearance) -> CGSize {
        let host = NSHostingController(rootView: content)
        host.view.appearance = appearance
        return host.sizeThatFits(in: CGSize(width: width, height: 400))
    }
}
