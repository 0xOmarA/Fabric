import AppKit
import FabricComponents
import SwiftUI
import Testing

/// The inset warning, menu, and activity table in the Settings sheets.
@MainActor
struct SettingsSheetPartsGalleryTests {
    /// Loaded and reset rows keep their headings when the body grows.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func activityAndWarningFitTheWideSheet(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let folder = URL(filePath: FileManager.default.currentDirectoryPath).appending(path: ".build/settings-sheet-gallery")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let native = try #require(NSAppearance(named: appearance.appearance))

        // Act
        var heights: [CGFloat] = []
        for count in [3, 40] {
            let controller = NSHostingController(rootView: Sample(count: count))
            controller.view.appearance = native
            let measure = controller.sizeThatFits(in: CGSize(width: 720, height: 680))
            let bitmap = try #require(ComponentGallery.bitmap(size: measure, appearance: appearance) { _ in controller.view })
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appending(path: "activity-\(count)-\(appearance).png"))
            heights.append(measure.height)
            #expect(measure.width == 720)
        }

        // Assert
        #expect(heights[0] <= heights[1])
        #expect(heights[1] < heights[0] + 340)
    }

    /// A local activity record.
    private struct Activity: Identifiable {
        /// The sequence ID within a page.
        let id: Int
    }

    /// A quiet standard button face for the contact menu in the sample.
    private struct MenuButtonStyle: ButtonStyle {
        /// Leaves activation to the native menu.
        func makeBody(configuration: Configuration) -> some View {
            configuration.label.padding(.horizontal, 8).padding(.vertical, 4)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
        }
    }

    /// One populated sheet with the native and passive component slots.
    private struct Sample: View {
        /// The row count lets the sample exercise the table's viewport.
        let count: Int

        /// Shows the full measured layout.
        var body: some View {
            SheetShell("Example App Activity", size: .wideTable, surface: Color(nsColor: .windowBackgroundColor)) {
                Text("Example App Activity").font(.title2.bold())
            } close: {
                Button("×") {}.frame(width: 28, height: 28)
            } content: {
                FormActionMenu(
                    "Add Email or Phone Number",
                    disclosure: NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil),
                    style: MenuButtonStyle()
                ) {
                    Button("Add Email Address…") {}
                    Button("Add Phone Number…") {}
                }
                FormFeedbackLine(.warningCard, fill: .orange.opacity(0.15)) {
                    FormFeedbackLine<EmptyView, EmptyView, EmptyView>.warningGlyph(
                        NSImage(systemSymbolName: "exclamationmark.triangle", accessibilityDescription: nil), tint: .orange)
                } words: {
                    Text("Signing out will remove keys saved only on this Mac.").font(.body)
                } action: {
                    EmptyView()
                }
                FormActivityTable(
                    headings: ["Time", "App", "Account", "Action", "Conversation", "Result"],
                    rows: (0..<count).map { Activity(id: $0) }, rule: Color(nsColor: .separatorColor), hasMore: count > 5,
                    values: { $0.id == count - 1 ? nil : ["9:41 AM", "Example App", "@robin:example.org", "Read", "Design", "Allowed"] },
                    accessibleRow: { "Activity \($0.id + 1)" }
                ) { value, kind in
                    Text(value).fontWeight(kind == .heading ? .semibold : .regular)
                } reset: {
                    Text("Activity history was cleared.").foregroundStyle(.secondary)
                } more: {
                    Button("Show More") {}
                }
            } footer: {
                Button("Done") {}
            }
        }
    }
}
