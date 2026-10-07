package import AppKit
package import FabricPresentation
package import FabricUI

/// Help › Export Logs… and Help › Report a Problem (ES 1.11, PN 1.14): a sheet on the main window holding FabricUI's
/// log-export form (what is included, that private values are redacted, the save panel, the typed result) and a Close
/// button, so the sheet can be dismissed before, during or after an export. PN's exporter writes the file off the main
/// actor from `OSLogStore`, which for an administrator includes earlier and crashed instances of the app and the agent.
///
/// ```swift
/// let sheet = ExportLogsSheet(model: LogExportModel(exporter: PlatformLogExporter()), chooser: PanelFileChooser()) { window.endSheet($0) }
/// window.beginSheet(sheet.window)
/// ```
package final class ExportLogsSheet: NSViewController {
    /// The form's model.
    package let model: LogExportModel
    /// The save panel.
    private let chooser: any FileChoosing
    /// Called when the user closes the sheet.
    private let close: (ExportLogsSheet) -> Void
    /// The Close button.
    package let closeButton = NSButton(title: "Close", target: nil, action: nil)

    /// A sheet over `model`, choosing the file with `chooser`, ending through `close`.
    package init(model: LogExportModel, chooser: any FileChoosing, close: @escaping (ExportLogsSheet) -> Void) {
        self.model = model
        self.chooser = chooser
        self.close = close
        super.init(nibName: nil, bundle: nil)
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
        closeButton.setAccessibilityLabel("Close")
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

/// The Settings window (ES 1.8.11): FabricUI's settings root over a `SettingsModel`, with the panes this window offers;
/// Advanced holds Export Logs. A pane without its model in this build shows one sentence saying so rather than an empty
/// form.
package final class SettingsWindowController: NSWindowController {
    /// The settings model: the selected pane and whether the window is open.
    package let model: SettingsModel

    /// A Settings window over `model`, whose Advanced pane exports through `exporter` and `chooser`.
    package init(model: SettingsModel, exporter: any LogExporting, chooser: any FileChoosing) {
        self.model = model
        let advanced = LogExportModel(exporter: exporter)
        let content = FormHosting.settings(model) { pane in
            switch pane {
            case .advanced:
                FormHosting.logExport(advanced, chooser: chooser)
            case .accounts, .notifications, .security, .appearance, .media, .calls, .storage:
                SettingsPlaceholder()
            }
        }
        let window = NSWindow(contentViewController: content)
        window.title = AppCopy.settingsTitle
        window.styleMask = [.titled, .closable, .resizable]
        window.setFrameAutosaveName("FabricSettingsWindow")
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    /// Controllers are built in code only.
    package required init?(coder: NSCoder) {
        nil
    }
}

/// A Settings pane this build has no form for: one sentence, read by VoiceOver as such.
private final class SettingsPlaceholder: NSViewController {
    /// The sentence.
    override func loadView() {
        let label = NSTextField(wrappingLabelWithString: AppCopy.paneUnavailable)
        label.textColor = .secondaryLabelColor
        label.setAccessibilityRole(.staticText)
        let container = NSView(frame: NSRect(x: 0, y: 0, width: 480, height: 200))
        label.frame = NSRect(x: 24, y: 80, width: 432, height: 40)
        label.autoresizingMask = [.width, .minYMargin, .maxYMargin]
        container.addSubview(label)
        view = container
    }
}
