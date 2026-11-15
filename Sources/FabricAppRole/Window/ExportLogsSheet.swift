package import AppKit
package import FabricUI

/// Help › Export Logs… and Help › Report a Problem (ES 1.11, PN 1.14): a sheet on the main window holding FabricUI's
/// log-export form (what is included, that private values are redacted, the save panel, the typed result) and a Close
/// button, so the sheet can be dismissed before, during or after an export. PN's exporter writes the file off the main
/// actor from `OSLogStore`, which for an administrator includes earlier and crashed instances of the app and the agent.
///
/// ```swift
/// let sheet = ExportLogsSheet(model: LogExportModel(exporter: PlatformLogExporter(), time: time), chooser: PanelFileChooser()) { window.endSheet($0) }
/// window.beginSheet(sheet.window)
/// ```
package final class ExportLogsSheet: NSViewController {
    /// The form's model.
    package let model: LogExportModel
    /// The save panel.
    private let chooser: any FileChoosing
    /// Called when the user closes the sheet.
    private let close: (ExportLogsSheet) -> Void
    /// The Close button: C67's outlined content button (`ContentButton`), with its hover and pressed look and the
    /// pointing hand, as the sheets' other buttons.
    package let closeButton = ContentButton(title: "Close", style: .outlined)

    /// A sheet over `model`, choosing the file with `chooser`, ending through `close`.
    package init(model: LogExportModel, chooser: any FileChoosing, close: @escaping (ExportLogsSheet) -> Void) {
        self.model = model
        self.chooser = chooser
        self.close = close
        super.init(nibName: nil, bundle: nil)
        title = LogExportCopy.title
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }

    /// The form above the Close button.
    package override func loadView() {
        let form = FormHosting.logExport(model, chooser: chooser)
        addChild(form)
        closeButton.target = self
        closeButton.action = #selector(closeSheet(_:))
        closeButton.keyEquivalent = "\u{1b}"
        closeButton.setVoiceOverLabel("Close")
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 260))
        form.view.frame = NSRect(x: 0, y: 48, width: 480, height: 212)
        form.view.autoresizingMask = [.width, .height]
        closeButton.frame = NSRect(x: 480 - 104, y: 12, width: 92, height: 28)
        closeButton.autoresizingMask = [.minXMargin, .maxYMargin]
        container.addSubview(form.view)
        container.addSubview(closeButton)
        view = container
    }

    /// The user closed the sheet.
    @objc package func closeSheet(_ sender: Any?) {
        close(self)
    }
}
