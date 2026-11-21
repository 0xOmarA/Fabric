package import AppKit
internal import FabricComponents
package import SwiftUI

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

    /// A sheet over `model`, choosing the file with `chooser`, ending through `close`.
    package init(
        model: LogExportModel, chooser: any FileChoosing, purpose: LogExportPurpose = .export, close: @escaping (ExportLogsSheet) -> Void
    ) {
        let button = ContentButton(title: "Close", style: .outlined)
        self.model = model
        self.close = close
        closeButton = button
        let shell = SheetShell(purpose.title, size: .logExport) {
            EmptyView()
        } close: {
            EmptyView()
        } content: {
            LogExportRows(model: model, chooser: chooser, purpose: purpose).frame(width: PreferencesRows.measure, alignment: .leading)
                .padding(SheetShellMetrics.exportRowInset)
        } footer: {
            LogExportCloseButton(button: button)
                .frame(width: SheetShellMetrics.exportCloseSize.width, height: SheetShellMetrics.exportCloseSize.height)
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
}

/// Places the window controller's native button in the shell's footer.
private struct LogExportCloseButton: NSViewRepresentable {
    /// The native button supplying Escape, focus and the outlined style.
    let button: ContentButton

    /// The sheet hosts the configured button.
    func makeNSView(context: Context) -> ContentButton { button }

    /// The controller owns the Close action and title.
    func updateNSView(_ view: ContentButton, context: Context) {}
}
