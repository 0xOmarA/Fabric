package import AppKit
package import FabricComponents
package import SwiftUI
internal import FabricPresentation

/// Help › Export Logs… and Help › Report a Problem (ES 1.11, PN 1.14): a sheet on the main window holding FabricUI's
/// log-export form (what is included, that private values are redacted, the save panel, the typed result) and a Close
/// button, so the sheet can be dismissed before, during or after an export. PN's exporter writes the file off the main
/// actor from `OSLogStore`, which for an administrator includes earlier and crashed instances of the app and the agent.
///
/// ```swift
/// let sheet = ExportLogsSheet(model: LogExportModel(exporter: PlatformLogExporter(), time: time), chooser: PanelFileChooser()) { window.endSheet($0) }
/// SheetWindow(fitting: sheet).begin(on: window)
/// ```
package final class ExportLogsSheet: FormSheetHostingController<AnyView> {
    /// The form's model.
    package let model: LogExportModel
    /// Called when the user closes the sheet.
    private let close: (ExportLogsSheet) -> Void
    /// The Close button: C67's outlined content button (`ContentButton`), with its hover and pressed look and the
    /// pointing hand, as the sheets' other buttons.
    package let closeButton: ContentButton
    /// What a saved report's buttons do; Report a Problem only.
    private let report: LogReportActions?

    /// A sheet over `model`, choosing the file with `chooser`, ending through `close`.
    package init(
        model: LogExportModel, chooser: any FileChoosing, purpose: LogExportPurpose = .export, report: LogReportActions? = nil,
        close: @escaping (ExportLogsSheet) -> Void
    ) {
        let button = ContentButton(title: "Close", style: .outlined)
        self.model = model
        self.close = close
        self.report = report
        closeButton = button
        // The title is drawn at the sheet's head and the save button joins Close at the trailing end (C-137: the sheet had
        // no drawn title and read action first, Save Report… above the words it acts on).
        let shell = SheetShell(purpose.title, size: .logExport) {
            PrefsText(purpose.title, role: .sheetTitle, colour: .fixed(.bodyText))
        } close: {
            EmptyView()
        } content: {
            LogExportRows(model: model, chooser: chooser, purpose: purpose, report: report, actionInFooter: true)
                .padding(.vertical, SheetShellMetrics.exportRowInset)
        } footer: {
            NativeFormControl(size: SheetShellMetrics.exportCloseSize, make: { button }, update: { _ in })
                .frame(width: SheetShellMetrics.exportCloseSize.width, height: SheetShellMetrics.exportCloseSize.height)
            LogExportFooterAction(model: model, chooser: chooser, purpose: purpose)
        }
        super.init(rootView: AnyView(shell), title: purpose.title)
        button.target = self
        button.action = #selector(closeSheet(_:))
        button.keyEquivalent = "\u{1b}"
        button.setVoiceOverLabel("Close")
    }

    /// Controllers are built in code only.
    @available(*, unavailable)
    @MainActor package dynamic required init?(coder: NSCoder) { nil }

    /// The user closed the sheet.
    @objc package func closeSheet(_ sender: Any?) {
        close(self)
    }

    /// The saved report, once one was written.
    package var savedReport: URL? {
        guard report != nil, case .finished(let url, .written) = model.state else { return nil }
        return url
    }

    /// Email Report…: a new email with the saved report attached.
    package func emailReport() {
        if let file = savedReport { report?.email(file) }
    }

    /// Show in Finder: the saved report selected in Finder.
    package func showReportInFinder() {
        if let file = savedReport { report?.reveal(file) }
    }
}
