import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The short departure warning retains its measured inset and password forms share one submission condition.
@MainActor
struct AccountConsentGalleryTests {
    /// A one-line warning has 12 pt padding above and below its 20 pt words.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func shortConsentWarningKeepsItsWarningInset(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let inset = FormFeedbackLine(.warningCard, fill: .orange) {
            Color.black.frame(width: 16, height: 16)
        } words: {
            Color.gray.frame(width: 90, height: 20)
        } action: {
            EmptyView()
        }
        let host = NSHostingController(rootView: inset)
        let proposed = CGSize(width: 290, height: 200)
        host.view.appearance = NSAppearance(named: appearance.appearance)

        // Act
        let size = host.sizeThatFits(in: proposed)
        let draw = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host.view })

        // Assert
        #expect(size == CGSize(width: 290, height: 44))
        #expect(draw.pixelsHigh == 88)
    }

    /// Blank current credentials are allowed only when Current Password is absent.
    @Test(arguments: [false, true])
    func passwordNeedsTheDisplayedFields(currentRequired: Bool) {
        // Arrange
        let states = [(false, true, true, false), (true, true, true, false), (true, false, true, false), (true, true, false, false), (true, true, true, true)]

        // Act
        let permitted = states.map { hasCurrent, hasNew, agrees, waiting in
            PasswordFormReadiness.canSubmit(currentRequired: currentRequired, hasCurrent: hasCurrent, hasNew: hasNew, matches: agrees, pending: waiting)
        }

        // Assert
        #expect(permitted == [!currentRequired, true, false, false, false])
    }
}
