import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Measured Settings layouts show the real controls when the surrounding row changes.
@MainActor
struct SettingsControlRowsTests {
    /// A group uses a second line as soon as its actions no longer fit together.
    @Test func actionsReflowAtTheirCombinedWidth() {
        // Arrange
        let actions = SettingsActionGroup {
            Color.red.frame(width: 60, height: 20)
            Color.blue.frame(width: 50, height: 20)
        }
        let inlineWidth = 110 + SettingsControlRowMetrics.actionGap

        // Act
        let wide = NSHostingView(rootView: actions.frame(width: inlineWidth)).fittingSize
        let narrow = NSHostingView(rootView: actions.frame(width: inlineWidth - 1)).fittingSize

        // Assert
        #expect(wide.height == 20)
        #expect(narrow.height == 40 + SettingsControlRowMetrics.actionGap)
    }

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
        let banner = SettingsBannerPlacement {
            Color.blue.frame(width: 80, height: 34)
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
