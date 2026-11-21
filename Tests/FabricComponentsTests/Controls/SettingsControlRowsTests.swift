import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Measured Settings layouts show the real controls when the surrounding row changes.
@MainActor
struct SettingsControlRowsTests {
    /// A note adds its own height when visible and an editor stays aligned in either case.
    @Test(arguments: ComponentGalleryAppearance.allCases, [true, false])
    func editorRowsHoldTheirLabelEditorAndNote(appearance: ComponentGalleryAppearance, hasNote: Bool) throws {
        // Arrange
        let row = SettingsEditorRow(width: 100) {
            Color.red.frame(width: 40, height: 12)
        } entry: {
            Color.blue.frame(width: 80, height: 36)
        } notes: {
            if hasNote {
                SettingsFieldNote { Color.green.frame(width: 50, height: 9) }
            }
        }
        let host = NSHostingView(rootView: row.fixedSize())
        let expectedHeight: CGFloat = hasNote ? 77 : 64

        // Act
        let size = host.fittingSize
        let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host })

        // Assert
        #expect(size == CGSize(width: 100, height: expectedHeight))
        #expect(bitmap.pixelsWide == 200 && bitmap.pixelsHigh == Int(expectedHeight * 2))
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
        #expect(questionSize == CGSize(width: 44, height: 28))
        #expect(overall == CGSize(width: 80, height: 92) && bitmap.pixelsHigh == 184)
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
