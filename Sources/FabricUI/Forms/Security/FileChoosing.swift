package import AppKit
internal import FabricMedia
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
    /// The picture to read (Choose Photo…, DESIGN 3.24.2): an open panel for one file that offers images only, or `nil`
    /// when the user cancelled it.
    func choosePicture() -> URL?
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

    /// Shows the open panel for one picture (`picturePanel()`).
    package func choosePicture() -> URL? {
        let panel = Self.picturePanel()
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// The open panel `choosePicture()` runs, configured and not shown: one file, no folder, and only the image types
    /// (`PictureTypes.chooserTypes`) can be chosen. Tests read its configuration without running it.
    package static func picturePanel() -> NSOpenPanel {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = PictureTypes.chooserTypes
        return panel
    }

    /// Shows an open panel for one file.
    package func chooseImportSource() -> URL? {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        return panel.runModal() == .OK ? panel.url : nil
    }
}
