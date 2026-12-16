import AppKit
@_spi(FabricRenderer) import FabricComponents
import SwiftUI
import Testing

/// Settings cards share the same column across populated and informational states.
@MainActor
struct SettingsListGalleryTests {
    /// Shows a separator and a native remove target when there are rows, and the measured well otherwise.
    @Test(arguments: ComponentGalleryAppearance.allCases, [false, true])
    func listAndEmptyWellFitTheSameColumn(appearance: ComponentGalleryAppearance, empty: Bool) throws {
        // Arrange
        let font = NSFont.systemFont(ofSize: 15)
        let ink = Color(nsColor: .labelColor)
        let fill = Color(nsColor: .controlBackgroundColor)
        let edge = Color(nsColor: .separatorColor)
        let placeholder = SettingsEmptyList(mark: NSImage(systemSymbolName: "info.circle", accessibilityDescription: nil), ink: ink, fill: fill) {
            FormReadingText("There are no saved entries.", font: font, lineHeight: 22, ink: ink)
        }
        let card = SettingsListCard(
            rows: empty ? [] : ["First entry", "Second entry"], id: \.self,
            colours: (fill, edge), placeholder: placeholder
        ) { title in
            FormReadingText(title, font: font, lineHeight: 22, ink: ink)
        } remove: { title in
            Button {} label: {
                SettingsListRemoveMark(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: nil), ink: ink)
            }
            .buttonStyle(.plain).accessibilityLabel("Remove \(title)")
        }
        let key = FormShortcutKey(
            "Return", font: .systemFont(ofSize: FormShortcutKey.fontSize), colours: (ink, fill, edge))
        let sample = VStack(alignment: .leading, spacing: 10) {
            card
            ChoiceRowTitle(press: {}) {
                HStack {
                    FormReadingText("Apply with", font: font, ink: ink)
                    key
                }
            }
        }.padding(12).background(Color(nsColor: .windowBackgroundColor))
        let host = NSHostingController(rootView: sample)
        let width: CGFloat = 390
        host.view.appearance = NSAppearance(named: appearance.appearance)

        // Act
        let size = host.sizeThatFits(in: CGSize(width: width, height: 220))
        let pixels = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in host.view })
        try GalleryOutput.composer.save(pixels, as: "settings-list-\(appearance)-\(empty ? "empty" : "populated")")

        // Assert
        #expect(size.width == width)
        #expect(size.height >= (empty ? 48 : 73) + 24)
        #expect(pixels.pixelsWide == Int(width * 2))
    }
}
