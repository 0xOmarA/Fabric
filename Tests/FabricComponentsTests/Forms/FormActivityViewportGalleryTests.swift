import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Loading the first full page keeps the same title, filter, and actions in the activity sheet.
@MainActor
struct FormActivityViewportGalleryTests {
    /// A held read, a refusal line and fifty records need one sheet height, so the attached sheet never crops.
    @Test(arguments: ComponentGalleryAppearance.allCases)
    func loadingTheFirstPageKeepsTheSheetHeight(appearance: ComponentGalleryAppearance) throws {
        // Arrange
        let folder = ProcessInfo.processInfo.environment["FABRIC_COMPONENT_GALLERY_DIR"].map { URL(filePath: $0, directoryHint: .isDirectory) }
            ?? URL(filePath: FileManager.default.currentDirectoryPath).appending(path: ".build/settings-sheet-gallery")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let native = try #require(NSAppearance(named: appearance.appearance))
        let states: [(name: String, count: Int?)] = [("reading", nil), ("one", 1), ("fifty", 50)]
        var sizes: [CGSize] = []

        // Act
        for state in states {
            let controller = NSHostingController(rootView: Sample(count: state.count))
            controller.view.appearance = native
            let size = controller.sizeThatFits(in: CGSize(width: 720, height: 2_000))
            let bitmap = try #require(ComponentGallery.bitmap(size: size, appearance: appearance) { _ in controller.view })
            let png = try #require(bitmap.representation(using: .png, properties: [:]))
            try png.write(to: folder.appending(path: "activity-viewport-\(state.name)-\(appearance).png"))
            sizes.append(size)
        }

        // Assert
        let first = try #require(sizes.first)
        #expect(sizes.allSatisfy { $0 == first })
        #expect(first.width == SheetShellSize.wideTable.width)
        #expect(first.height > FormActivityTableLayout.reservedHeight)
        #expect(first.height < 640)
    }

    /// A stable reading in the activity list.
    private struct Activity: Identifiable {
        /// The sequence number within the page.
        let id: Int
    }

    /// The shipped shell, App filter and bounded table with no page, an empty page or a full page.
    private struct Sample: View {
        /// The rows of the loaded page, or nothing while the first page is read.
        let count: Int?

        /// Shows the full measured layout.
        var body: some View {
            SheetShell(
                "Agent Activity", size: .wideTable, surface: Color(nsColor: .windowBackgroundColor), leading: AnyView(Button("Clear History…") {})
            ) {
                Text("Agent Activity").font(.title2.bold())
            } close: {
                Button("×") {}.frame(width: 28, height: 28)
            } content: {
                HStack {
                    Text("App")
                    Picker("", selection: .constant(0)) {
                        Text("All Apps").tag(0)
                        Text("Example App").tag(1)
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                FormActivityViewport {
                    if let count {
                        FormActivityTable(
                            headings: ["Time", "App", "Account", "Action", "Conversation", "Result"],
                            rows: (0..<count).map { Activity(id: $0) }, rule: Color(nsColor: .separatorColor), hasMore: count > 1,
                            values: { ["9:41 AM", "Example App", "@river:example.org", "Read", "Planning", "Allowed \($0.id + 1)"] },
                            accessibleRow: { "Activity \($0.id + 1)" }
                        ) { value, kind in
                            Text(value).fontWeight(kind == .heading ? .semibold : .regular)
                        } reset: {
                            Text("Activity history was cleared.").foregroundStyle(.secondary)
                        } more: {
                            Button("Show More") {}
                        }
                    } else {
                        Text("Reading activity…").foregroundStyle(.secondary)
                    }
                }
            } footer: {
                Button("Done") {}
            }
        }
    }
}
