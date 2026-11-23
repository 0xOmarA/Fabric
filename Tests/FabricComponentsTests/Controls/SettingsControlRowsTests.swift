import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Measured Settings layouts show the real controls when the surrounding row changes.
@MainActor
struct SettingsControlRowsTests {
    /// Buttons fit in their 8 pt group and standalone actions and banners take their own row spacing.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func actionAndBannerRowsHaveTheirMeasuredSpacing(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let actions = SettingsActionGroup(standalone: true) {
            Color.red.frame(width: 18, height: 8)
            Color.blue.frame(width: 18, height: 8)
        }
        let question = SettingsConfirmationLine {
            Color.green.frame(width: 30, height: 8)
        } actions: {
            SettingsActionGroup {
                Color.red.frame(width: 18, height: 8)
                Color.blue.frame(width: 18, height: 8)
            }
        }
        let banner = SettingsBannerPlacement(size: CGSize(width: 80, height: 34)) {
            Color.blue
        }
        let row = VStack(alignment: .leading, spacing: 0) {
            actions
            question
            banner
        }
        let host = NSHostingView(rootView: row.fixedSize())

        // Act
        let actionSize = NSHostingView(rootView: actions.fixedSize()).fittingSize
        let questionSize = NSHostingView(rootView: question.fixedSize()).fittingSize
        let overall = host.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: overall, appearance: appearance) { _ in host })

        // Assert
        #expect(actionSize == CGSize(width: 44, height: 18))
        #expect(questionSize == CGSize(width: 44, height: 22))
        #expect(overall == CGSize(width: 80, height: 86) && bitmap.pixelsHigh == 172)
    }
}
