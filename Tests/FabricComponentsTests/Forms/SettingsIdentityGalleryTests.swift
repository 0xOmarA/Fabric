import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Settings identity layouts for a cached app icon, blocked person, and transcript size preview.
@MainActor
struct SettingsIdentityGalleryTests {
    /// Changing the preview's font grows its body and keeps the native control at the same footprint.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func identityRowsFitBothTranscriptSizes(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let folder = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: ".build/settings-identity-gallery")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let native = try #require(NSAppearance(named: appearance.appearance))

        // Act
        var heights: [CGFloat] = []
        for size in [CGFloat(15), CGFloat(30)] {
            let controller = NSHostingController(rootView: Sample(textSize: size))
            controller.view.appearance = native
            let measure = controller.sizeThatFits(in: CGSize(width: 496, height: 450))
            let bitmap = try #require(ComponentGallery.bitmap(size: measure, appearance: appearance) { _ in controller.view })
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appending(path: "text-\(Int(size))-\(appearance).png"))
            heights.append(measure.height)
        }

        // Assert
        #expect(heights.count == 2)
        #expect(heights[0] + 20 < heights[1])
    }

    /// Displays the three identity treatments used by Settings.
    private struct Sample: View {
        /// The size the example's sender and message use.
        let textSize: CGFloat

        /// Shows the settings preview using the library's identity and native host views.
        var body: some View {
            VStack(alignment: .leading, spacing: 20) {
                SettingsInlineIdentity {
                    portrait(side: 28)
                } name: {
                    Text("Robin").font(.body)
                } id: {
                    Text("@robin:example.org").foregroundStyle(.secondary)
                }
                SettingsExampleCard(maximumWidth: 448, fill: Color(nsColor: .controlBackgroundColor), border: Color(nsColor: .separatorColor)) {
                    Text("Text size")
                } content: {
                    MessageExampleRow(
                        sender: .init("Robin", font: .system(size: textSize, weight: .bold), ink: .primary),
                        time: .init("9:41 AM", font: .system(size: textSize * 0.8), ink: .secondary),
                        message: .init("The new header spacing works. Can we ship it Thursday?", font: .system(size: textSize), ink: .primary),
                        avatarGap: 10
                    ) {
                        portrait(side: 36)
                    }
                }
                NativeFormControl(size: CGSize(width: 48, height: 48), make: { CachedFormIconImageView<String>() }) { view in
                    view.show("example.org", side: 48) {
                        NSImage(systemSymbolName: "app.fill", accessibilityDescription: nil) ?? NSImage()
                    }
                }
            }
            .padding(24)
            .frame(width: 496, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor))
        }

        /// The fixture's decorative portrait placeholder.
        private func portrait(side: CGFloat) -> some View {
            RoundedRectangle(cornerRadius: 8).fill(.purple).frame(width: side, height: side)
                .overlay(Text("R").foregroundStyle(.white))
        }
    }
}
