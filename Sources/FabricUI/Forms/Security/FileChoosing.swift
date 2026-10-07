internal import AppKit
package import Foundation

/// Lets the user pick the file a key export writes or a key import reads (ES 1.8.11). The production chooser shows
/// the system panels; tests answer with fixed URLs, so no test opens a panel.
///
/// ```swift
/// guard let destination = chooser.chooseExportDestination(suggestedName: "fabric-keys.txt") else { return }
/// ```
package protocol FileChoosing {
    /// The file to write, or `nil` when the user cancelled the panel.
    func chooseExportDestination(suggestedName: String) -> URL?
    /// The file to read, or `nil` when the user cancelled the panel.
    func chooseImportSource() -> URL?
}

/// The system open and save panels.
package struct PanelFileChooser: FileChoosing {
    /// A chooser that shows the system panels.
    package init() {}

    /// Shows a save panel with `suggestedName`.
    package func chooseExportDestination(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Shows an open panel for one file.
    package func chooseImportSource() -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
