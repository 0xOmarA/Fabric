import AppKit
import FabricComponents
import SwiftUI
import Testing

/// Fits the shared SwiftUI sheet host through its native title, file panel anchor and footer.
@MainActor
struct FormSheetBridgeGalleryTests {
    /// The host preserves its window and footer across the five log-export presentation states.
    @Test(arguments: ComponentGalleryAppearance.allCases, SampleState.allCases)
    func logExportKeepsItsNativeFooter(appearance: ComponentGalleryAppearance, state: SampleState) throws {
        // Arrange
        _ = NSApplication.shared
        let anchor = HostWindow()
        let closeSize = SheetShellMetrics.exportCloseSize
        let close = ContentButtonView(
            .title("Close", .systemFont(ofSize: 13, weight: .semibold)),
            metrics: ContentButtonMetrics(height: closeSize.height, radius: 6, padding: 12, outlineWidth: 0, fixedWidth: closeSize.width)
        ) { _, _, _ in ContentButtonColours(fill: .controlBackgroundColor, ink: .labelColor) }
        close.keyEquivalent = "\u{1B}"
        let body = NSView()
        let sample = ExportSample(state: state, anchor: anchor, close: close, bodyProbe: body)
        let controller = FormSheetHostingController(rootView: sample, title: "Export Logs")
        let window = NSWindow(contentViewController: controller)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance.appearance)
        defer { window.close() }
        let fitted = controller.sheetFittingSize

        // Act
        window.setContentSize(fitted)
        window.layoutIfNeeded()
        controller.view.layoutSubtreeIfNeeded()
        controller.nameSheet("Export Logs")
        let bitmap = try #require(ComponentGallery.bitmap(size: fitted, appearance: appearance) { _ in controller.view })
        try FrameGalleryPicture.write(bitmap, named: "log-export-\(appearance)-\(state)")

        let bodyFrame = body.convert(body.bounds, to: controller.view)

        // Assert
        #expect(bodyFrame.minX == 20 && bodyFrame.maxX == 460)
        #expect(fitted.width == 480 && fitted.height >= 260)
        #expect(anchor.window === window)
        #expect(close.isDescendant(of: controller.view))
        #expect(close.keyEquivalent == "\u{1B}" && close.frame.size == SheetShellMetrics.exportCloseSize)
        #expect(window.accessibilityTitle() == "Export Logs")
    }

    /// The cover states of the explanation and status row.
    nonisolated enum SampleState: String, CaseIterable, Sendable {
        /// The file has not been chosen yet.
        case idle
        /// The exporter is writing.
        case writing
        /// The saved file has a long display name.
        case written
        /// The file cannot be written.
        case refused
        /// The write is taking longer than expected.
        case timedOut

        /// Visible title of the current form state.
        var caption: String {
            switch self {
            case .idle: "Export Logs…"
            case .writing: "Writing the log…"
            case .written: "Wrote 19 log lines to Weekly operations log for the support and moderation archive of example.org.txt."
            case .refused: "The file could not be written. Choose another place."
            case .timedOut: "That is taking longer than expected. The file may still be completed."
            }
        }

        /// Whether the result can be dismissed from the body.
        var hasOutcome: Bool { self != .idle && self != .writing }
    }

    /// The same measured sheet, with the production state boundary supplied as fixture text.
    private struct ExportSample: View {
        /// The current writing outcome.
        let state: SampleState
        /// The window anchor handed to a file panel.
        let anchor: HostWindow
        /// The native button, kept by the window.
        let close: NSButton
        /// Records the arranged export body without drawing a second surface.
        let bodyProbe: NSView

        /// The explanation stays under the current action or status.
        var body: some View {
            SheetShell("Export Logs", size: .logExport, surface: Color(nsColor: .windowBackgroundColor)) {
                EmptyView()
            } close: {
                EmptyView()
            } content: {
                FormExplainedControl(placement: state == .idle ? .action : .status) {
                    if state == .idle {
                        Button(state.caption) {}
                    } else {
                        VStack(alignment: .leading, spacing: 12) {
                            Text(state.caption)
                            if state.hasOutcome { Button("Done") {} }
                        }
                    }
                } explanation: {
                    Text("Saves the last 24 hours of logs to a file you choose.")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(NativeFormControl(make: { bodyProbe }, update: { _ in }))
                .readFormWindow(anchor)
                .padding(.vertical, SheetShellMetrics.exportRowInset)
            } footer: {
                NativeFormControl(size: SheetShellMetrics.exportCloseSize, make: { close }, update: { _ in })
                    .frame(width: SheetShellMetrics.exportCloseSize.width, height: SheetShellMetrics.exportCloseSize.height)
            }
        }
    }
}
