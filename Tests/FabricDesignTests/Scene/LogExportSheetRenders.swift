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
            ("long-filename", .finished(location, .written(LogExportSummary(scope: .thisProcess, entries: 19))), "Wrote 19 log lines", false),
            ("timed-out", .finished(location, .timedOut), "taking longer than expected", false),
        ]
        var renders: [(RenderOutput, [String], String, Bool)] = []

        // Act
        for appearance in RenderSet.a.appearances {
            for (state, facts, expected, chooseAnother) in samples {
                let model = LogExportModel(exporter: RecordedExports(), time: ManualTimeSource().timeSource)
                model.move(to: facts)
                let sheet = ExportLogsSheet(model: model, chooser: ChosenFile(url: location)) { _ in }
                let window = SheetWindow(fitting: sheet)
                window.isReleasedWhenClosed = false
                defer { window.close() }
                let output = try render(window, state: state, appearance: appearance, size: sheet.sheetFittingSize, into: folder)
                let accessibility = output.sidecar.views.compactMap { $0.accessibility?.label }
                renders.append((output, RenderedText.texts(in: output.sidecar) + accessibility, expected, chooseAnother))
            }
        }

        // Assert
        #expect(renders.count == 12)
        for (output, text, expected, chooseAnother) in renders {
            #expect(output.sidecar.render.size.width == 480)
            #expect(output.sidecar.render.size.height >= 260)
            #expect(RenderedText.contains("Close", in: text))
            #expect(RenderedText.contains(expected, in: text))
            #expect(!RenderedText.contains("Done", in: text))
            #expect(RenderedText.contains("Choose Another Location", in: text) == chooseAnother)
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

    /// Mistake: Report a Problem drawn action first (C-137): no drawn title, Save Report… at the top left above the words
    /// it acts on, Close alone at the bottom right. As every sheet of the app: the title drawn at its head, then the
    /// words, then Close and Save Report… together on the footer's row, the action at the trailing end; light and dark.
    /// (The render's window draws its own title beside the traffic lights; the sheet's own title starts at its rows' inset.)
    @Test func reportAProblemReadsTitleWordsThenItsButtonsTogether() throws {
        // Arrange
        DrawnTextReader.enable()
        let folder = try DesignRenders.folder(named: "forms")
        let location = URL(filePath: "/Users/Shared/fabric-gallery").appending(path: "Fabric report.txt")

        // Act
        var outputs: [RenderOutput] = []
        for appearance in RenderSet.a.appearances {
            let model = LogExportModel(exporter: RecordedExports(), time: ManualTimeSource().timeSource)
            let sheet = ExportLogsSheet(
                model: model, chooser: ChosenFile(url: location), purpose: .report, report: LogReportActions(email: { _ in }, reveal: { _ in })
            ) { _ in }
            let window = SheetWindow(fitting: sheet)
            window.isReleasedWhenClosed = false
            defer { window.close() }
            outputs.append(try render(window, state: "report-order", appearance: appearance, size: sheet.sheetFittingSize, into: folder))
        }

        // Assert
        for output in outputs {
            let titles = RenderedText.frames(of: LogExportCopy.reportTitle, in: output.sidecar)
            let title = try #require(titles.first { $0.x < 40 }, "the sheet draws its title: \(titles)")
            let words = try #require(RenderedText.frames(of: "whoever helps you with Fabric", in: output.sidecar).first)
            let save = try #require(RenderedText.buttons(titled: LogExportCopy.reportButton, in: output.sidecar).first)
            let close = try #require(RenderedText.buttons(titled: "Close", in: output.sidecar).first)
            #expect(title.y < words.y, "title \(title), words \(words)")
            #expect(save.y > words.y + words.height, "Save Report… \(save) under the words \(words)")
            #expect(abs((save.y + save.height / 2) - (close.y + close.height / 2)) <= 2, "Save Report… \(save) on Close's row \(close)")
            #expect(save.x > close.x, "Save Report… \(save) after Close \(close)")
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
