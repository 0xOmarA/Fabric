import AppKit
import FabricComponents
import FabricPlatform
import FabricPresentation
import FabricTestHarness
import FabricTestScratchTesting
import FabricTestTime
import FabricUI
import Foundation
import SwiftUI
import Testing

/// The production Export Logs sheet keeps its explanation and native Close while the export changes state.
@MainActor
@Suite(.serialized, .scratchDirectory)
struct LogExportSheetRenders {
    /// The sheet fits its idle, writing (with its moving bar, then with the share read: V1N-14), failed, successful and
    /// timed-out content above the same footer.
    @Test func exportLogOutcomesKeepTheExplanationAndClose() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        let name = "Weekly operations log for the entire support and moderation archive of the example.org workspace.txt"
        let location = URL(filePath: "/Users/Shared/fabric-gallery").appending(path: name)
        let samples: [(String, LogExportState, String, Bool)] = [
            ("idle", .idle, "Export Logs", false),
            ("writing", .exporting(location), "Writing the log", false),
            ("writing-share", .exporting(location, share: 0.4), "Writing the log", false),
            ("destination-failed", .finished(location, .failed(.destinationUnwritable)), "Choose another place", true),
            ("long-filename", .finished(location, .written(LogExportSummary(scope: .thisProcess, entries: 19))), "Wrote 19 log lines", true),
            ("timed-out", .finished(location, .timedOut), "taking longer than expected", true),
        ]
        var renders: [(RenderOutput, [String], String, Bool)] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, facts, expected, done) in samples {
                let model = LogExportModel(exporter: RecordedExports(), time: ManualTimeSource().timeSource)
                model.move(to: facts)
                let sheet = ExportLogsSheet(model: model, chooser: ChosenFile(url: location)) { _ in }
                let window = SheetWindow(fitting: sheet)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let output = try render(window, state: state, appearance: appearance, size: sheet.sheetFittingSize, into: folder)
                let accessibility = output.sidecar.views.compactMap { $0.accessibility?.label }
                renders.append((output, RenderedText.texts(in: output.sidecar) + accessibility, expected, done))
            }
        }

        // Assert
        #expect(renders.count == 12)
        for (output, text, expected, done) in renders {
            #expect(output.sidecar.render.size.width == 480)
            #expect(output.sidecar.render.size.height >= 260)
            #expect(RenderedText.contains("Close", in: text))
            #expect(RenderedText.contains(expected, in: text))
            #expect(RenderedText.contains("Done", in: text) == done)
            #expect(RenderedText.contains("24 hours", in: text))
        }
    }

    /// Report a Problem (C-137) says what the report is for and offers Save Report… before the save, and once saved keeps
    /// the report with what to do next, Email Report… and Show in Finder, above the same footer, light and dark.
    @Test func reportAProblemSaysWhatToDoAndKeepsTheSavedReport() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        let location = URL(filePath: "/Users/Shared/fabric-gallery").appending(path: "Fabric report.txt")
        let samples: [(String, LogExportState, [String])] = [
            ("report-idle", .idle, [LogExportCopy.reportButton, "whoever helps you with Fabric"]),
            ("report-saved", .finished(location, .written(LogExportSummary(scope: .thisProcess, entries: 19))),
             [LogExportCopy.emailReport, LogExportCopy.showInFinder, "Saved Fabric report.txt"]),
        ]
        var renders: [(RenderOutput, [String], [String])] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, facts, expected) in samples {
                let model = LogExportModel(exporter: RecordedExports(), time: ManualTimeSource().timeSource)
                model.move(to: facts)
                let sheet = ExportLogsSheet(
                    model: model, chooser: ChosenFile(url: location), purpose: .report, report: LogReportActions(email: { _ in }, reveal: { _ in })
                ) { _ in }
                let window = SheetWindow(fitting: sheet)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let output = try render(window, state: state, appearance: appearance, size: sheet.sheetFittingSize, into: folder)
                let accessibility = output.sidecar.views.compactMap { $0.accessibility?.label }
                renders.append((output, RenderedText.texts(in: output.sidecar) + accessibility, expected))
            }
        }

        // Assert
        #expect(renders.count == 4)
        for (output, text, expected) in renders {
            #expect(output.sidecar.render.size.width == 480)
            #expect(RenderedText.contains("Close", in: text))
            #expect(expected.allSatisfy { RenderedText.contains($0, in: text) }, "\(expected) in \(text)")
            #expect(!RenderedText.contains("Wrote 19 log lines", in: text))
            #expect(text.joined(separator: " ").components(separatedBy: "say what you were doing").count - 1 == 1, "the instruction shows once: \(text)")
        }
    }

    /// The sheet host uses its fitted width and the supplied native title surface with either close state; a step that
    /// cannot be left draws no close control, in the same size (C-168).
    @Test func dialogRendersWithReachableAndDisabledClose() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        var renders: [(RenderOutput, [String])] = []

        // Act
        for (allowsClose, state) in [(true, "close-available"), (false, "close-disabled")] {
            let sheet = FormSheet("Review changes", closeLabel: "Close review", allowsClose: allowsClose, close: {}) {
                Text("Review the changes before continuing.")
            } footer: {
                Button("Continue") {}
            }
            let controller = FormSheetHostingController(rootView: sheet, title: "Review changes",
                                                        titleBarFill: { FabricColor.color(.cardBackground) })
            let window = SheetWindow(fitting: controller)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            let output = try render(window, state: state, appearance: .light, size: controller.sheetFittingSize, into: folder)
            renders.append((output, RenderedText.texts(in: output.sidecar) + output.sidecar.views.compactMap { $0.accessibility?.label }))
        }

        // Assert
        #expect(renders.count == 2)
        #expect(renders.allSatisfy { $0.0.sidecar.render.size.width == 520 })
        #expect(renders.allSatisfy { RenderedText.contains("Review changes", in: $0.1) })
        #expect(RenderedText.contains("Close review", in: renders[0].1))
        #expect(!RenderedText.contains("Close review", in: renders[1].1))
        #expect(renders[0].0.sidecar.render.size == renders[1].0.sidecar.render.size)
    }

    /// Captures the fitted host without presenting a real log or file panel.
    private func render(
        _ window: NSWindow, state: String, appearance: FabricTestHarness.DesignAppearance, size: CGSize, into folder: RenderRunFolder
    ) throws -> RenderOutput {
        let key = try RenderKey(surface: "c-export-logs", state: state, appearance: appearance,
                                size: DesignSize(width: Int(size.width.rounded()), height: Int(size.height.rounded())))
        return try WindowRenderer.render(window, RenderRequest(key: key), into: folder)
    }
}
