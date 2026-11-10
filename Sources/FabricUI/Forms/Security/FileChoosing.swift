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

/// The system open and save panels, each on the display the run asks for (`WindowScreenPlacement`).
package struct PanelFileChooser: FileChoosing {
    /// Where the panels open.
    private let screen: WindowScreenPlacement

    /// A chooser that shows the system panels on the display `screen` asks for.
    package init(screen: WindowScreenPlacement = .process) {
        self.screen = screen
    }

    /// Shows a save panel with `suggestedName`.
    package func chooseExportDestination(suggestedName: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        return screen.runModal(panel) == .OK ? panel.url : nil
    }

    /// Shows an open panel for one file.
    package func chooseImportSource() -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return screen.runModal(panel) == .OK ? panel.url : nil
    }
}
