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

    /// The visible error mark reserves one measured slot beside the note.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func errorGlyphKeepsItsSlotWithoutReplacingTheNote(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let glyph = NSImage(size: CGSize(width: 8, height: 6))
        let note = SettingsFieldNote(glyph: glyph, ink: .red) { Color.blue.frame(width: 24, height: 10) }
        let host = NSHostingView(rootView: note.fixedSize())

        // Act
        let size = host.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })

        // Assert
        #expect(size.width == 38 && bitmap.pixelsWide == 76)
    }

}
