internal import AppKit
internal import FabricComponents
internal import FabricPlatform
internal import FabricPresentation
internal import FabricStrings
package import Foundation
internal import SwiftUI

/// What a saved report's buttons do (C-137): attach it to a new email, or show it in Finder.
package struct LogReportActions {
    /// Opens a new email with the file attached.
    let email: (URL) -> Void
    /// Selects the file in Finder.
    let reveal: (URL) -> Void

    /// Actions of their parts.
    package init(email: @escaping (URL) -> Void, reveal: @escaping (URL) -> Void) {
        self.email = email
        self.reveal = reveal
    }
}

/// The menu action that opened the log form.
nonisolated package enum LogExportPurpose: Equatable, Sendable {
    /// Save the file and show the outcome in Fabric.
    case export
    /// Save the file and reveal it for the person reporting a problem.
    case report

    /// The form's visible and accessible title.
    var title: String { self == .report ? LogExportCopy.reportTitle : LogExportCopy.title }
}

/// The sentences of Settings → Advanced → Export Logs.
nonisolated package enum LogExportCopy {
    /// The export button.
    package static let button = "Export Logs…"
    /// The Export Logs sheet's name, which VoiceOver announces when it opens.
    package static let title = "Export Logs"
    /// The name of the reporting sheet.
    package static let reportTitle = "Report a Problem"
    /// What Report a Problem is for and what follows the save (C-137).
    package static let reportContinuation = "Save a report, then email it to whoever helps you with Fabric and say what you were doing when it went wrong. You choose whether and where to send it."
    /// Report a Problem's button.
    package static let reportButton = "Save Report…"
    /// Email Report…: a new email with the saved report attached.
    package static let emailReport = "Email Report…"
    /// Show in Finder: the saved report selected in Finder.
    package static let showInFinder = "Show in Finder"

    /// What a saved report says, with what to do next.
    package static func reportSaved(file: String) -> String {
        "Saved \(file). Email it to whoever helps you with Fabric and say what you were doing when it went wrong."
    }
    /// Explanation of what is exported: the period, and what the file can and cannot hold.
    package static var explanation: String { L10n.settingsLogExportExplanation() }
    /// Progress text.
    package static let exporting = "Writing the log…"
    /// Picks a replacement for an unwritable destination.
    static let chooseAnotherLocation = "Choose Another Location…"
    /// The dismiss button.
    package static let done = "Done"

    /// What the export ended with.
    package static func result(_ result: LogExportResult, file: String) -> String {
        switch result {
        case .written(let summary): "Wrote \(summary.entries) log lines to \(file)."
        case .failed(.storeUnavailable): "macOS did not let Fabric read its log."
        case .failed(.readFailed): "The log could not be read."
        case .failed(.destinationUnwritable): "The file could not be written. Choose another place."
        case .failed(.inputUnreadable): "A part of the log could not be read."
        case .timedOut: "That is taking longer than expected. The file may still be completed."
        }
    }
}

/// Settings › Advanced › Logs (3.24.12) in the Preferences rows: Export Logs… with its help line, then its progress
/// and its result as a status line.
///
/// ```swift
/// LogExportRows(model: export, chooser: PanelFileChooser())
/// ```
struct LogExportRows: View {
    /// The model whose state is shown.
    let model: LogExportModel
    /// Picks the file.
    let chooser: any FileChoosing
    /// Which command opened the form.
    let purpose: LogExportPurpose
    /// What a saved report's buttons do; Report a Problem only.
    let report: LogReportActions?
    /// Whether the save button stands in the sheet's footer beside Close (`LogExportFooterAction`), as the Help sheets
    /// draw it, rather than above the explanation, as Settings › Advanced does.
    let actionInFooter: Bool
    /// The window the rows are in, which the save panel is a sheet on.
    @State private var host = HostWindow()

    /// Keeps the same save flow in Settings and in both Help commands.
    init(
        model: LogExportModel, chooser: any FileChoosing, purpose: LogExportPurpose = .export, report: LogReportActions? = nil,
        actionInFooter: Bool = false
    ) {
        self.model = model
        self.chooser = chooser
        self.purpose = purpose
        self.report = report
        self.actionInFooter = actionInFooter
    }

    /// The export's disclosure, followed on Report a Problem by what the report is for until a report is saved, whose own
    /// line then says it, so the sentence never shows twice.
    private var explanation: String {
        let disclosure = LogExportCopy.explanation
        guard purpose == .report else { return disclosure }
        if case .finished(_, .written) = model.state { return disclosure }
        return disclosure + " " + LogExportCopy.reportContinuation
    }

    /// Fits the same disclosure under the current action or its result.
    var body: some View {
        FormExplainedControl(placement: placement) {
            switch model.state {
            case .idle where actionInFooter:
                EmptyView()
            case .idle:
                PrefsButtonRow([PrefsButton(purpose == .report ? LogExportCopy.reportButton : LogExportCopy.button) { model.begin(chooser: chooser, on: host.window) }])
            case .exporting(_, let share):
                VStack(alignment: .leading, spacing: SheetShellMetrics.exportBarGap) {
                    PrefsStatusLine(LogExportCopy.exporting)
                    LogExportBar(share: share)
                }
            case .finished(let url, .written) where purpose == .report:
                VStack(alignment: .leading, spacing: PrefsStatusLine.buttonGap) {
                    PrefsStatusLine(LogExportCopy.reportSaved(file: url.lastPathComponent))
                    if let report {
                        PrefsButtonRow([
                            PrefsButton(LogExportCopy.emailReport) { report.email(url) },
                            PrefsButton(LogExportCopy.showInFinder) { report.reveal(url) },
                        ])
                    }
                }
            case .finished(let url, .failed(.destinationUnwritable)):
                PrefsStatusLine(LogExportCopy.result(.failed(.destinationUnwritable), file: url.lastPathComponent),
                                button: PrefsButton(LogExportCopy.chooseAnotherLocation) { model.begin(chooser: chooser, on: host.window) })
            case .finished(let url, let result):
                PrefsStatusLine(LogExportCopy.result(result, file: url.lastPathComponent),
                                button: actionInFooter ? nil : PrefsButton(LogExportCopy.done) { model.dismiss() })
            }
        } explanation: {
            PrefsText(explanation, role: .prefsHelp, colour: .fixed(.metaText))
        }
        .readFormWindow(host)
    }

    /// The initial action includes its own lower inset.
    private var placement: FormExplainedControlPlacement {
        model.state == .idle && !actionInFooter ? .action : .status
    }
}

/// The Help sheets' save button in their footer, after Close (C-137): the sheet reads its title, its words, then its
/// buttons together at the trailing end, as every sheet of the app does. It shows while nothing was saved yet; the
/// result's own actions then stand under its line.
struct LogExportFooterAction: View {
    /// The model whose state decides whether the button shows.
    let model: LogExportModel
    /// Picks the file.
    let chooser: any FileChoosing
    /// Which command opened the sheet.
    let purpose: LogExportPurpose
    /// The window the save panel is a sheet on.
    @State private var host = HostWindow()

    /// What the button runs when pressed.
    @State private var press = LogExportFooterPress()

    /// The button while the form waits for it: the same 28 pt native button as Close beside it, in the primary green,
    /// so the footer's two buttons stand on one line at one height.
    var body: some View {
        if model.state == .idle {
            let title = purpose == .report ? LogExportCopy.reportButton : LogExportCopy.button
            NativeFormControl(make: {
                let button = ContentButton(title: title, style: .green)
                button.target = press
                button.action = #selector(LogExportFooterPress.pressed(_:))
                button.setVoiceOverLabel(title)
                return button
            }, update: { _ in
                press.run = { model.begin(chooser: chooser, on: host.window) }
            })
            .fixedSize()
            .readFormWindow(host)
        }
    }
}

/// The footer button's target: runs what the view last gave it.
@MainActor
final class LogExportFooterPress: NSObject {
    /// What a press runs.
    var run: () -> Void = {}

    /// The button was pressed.
    @objc func pressed(_ sender: Any?) {
        run()
    }
}

/// The bar under "Writing the log…" (V1N-14): how much of the period the export has read, or a moving bar until the
/// read first reports and where it cannot (the merged export of a user who is not an administrator), so a long read
/// never looks stopped.
struct LogExportBar: View {
    /// The share read, from 0 to 1, or nil while unknown.
    let share: Double?

    /// A small linear bar, determinate once the share is known.
    var body: some View {
        Group {
            if let share {
                ProgressView(value: share).accessibilityValue(Text(share.formatted(.percent.precision(.fractionLength(0)))))
            } else {
                ProgressView()
            }
        }
        .progressViewStyle(.linear)
        .controlSize(.small)
        .frame(maxWidth: SheetShellMetrics.exportBarWidth)
        .accessibilityLabel(LogExportCopy.exporting)
    }
}
