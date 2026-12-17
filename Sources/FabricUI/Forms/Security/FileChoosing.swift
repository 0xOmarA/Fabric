package import AppKit
internal import FabricPlatform
package import Foundation

/// Lets the user pick the file a key export or Export Logs writes or a key import reads (ES 1.8.11). The production
/// chooser shows the system panels, each as a sheet on the window the request came from (`FilePanels`); tests answer
/// with fixed URLs, so no test opens a panel.
///
/// ```swift
/// chooser.chooseExportDestination(suggestedName: "fabric-keys.txt", on: host.window) { destination in
///     if let destination { export(to: destination) }
/// }
/// ```
package protocol FileChoosing {
    /// Asks for the file to write, as a sheet on `window`; `chosen` hears it, or nil when the user cancelled.
    func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void)
    /// Asks for the JSON file to write, or nil when the user cancelled.
    func chooseJSONExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void)
    /// Asks for the file to read, as a sheet on `window`; `chosen` hears it, or nil when the user cancelled.
    func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void)
    /// Asks for the picture to read (Choose Photo…, DESIGN 3.24.2), as a sheet on `window`, in an open panel for one file
    /// that offers images only; `chosen` hears it, or nil when the user cancelled.
    func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void)
}

extension FileChoosing {
    /// A chooser without a system panel can answer a JSON save like any other save.
    package func chooseJSONExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        chooseExportDestination(suggestedName: suggestedName, on: window, chosen: chosen)
    }
}

/// The system open and save panels, each a sheet on the window that asked (`FilePanels`), so it shows on the display
/// that window was placed on (`WindowScreenPlacement`).
package struct PanelFileChooser: FileChoosing {
    /// The panels it runs.
    private let panels: FilePanels

    /// A chooser running `panels`: AppKit's by default.
    package init(panels: FilePanels = .system) {
        self.panels = panels
    }

    /// A save panel offering `suggestedName`, as a sheet on `window`.
    package func chooseExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        panels.choose(.save(suggestedName: suggestedName), on: window) { files in
            chosen(files.first)
        }
    }

    /// A save panel offering only JSON.
    package func chooseJSONExportDestination(suggestedName: String, on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        panels.choose(.save(suggestedName: suggestedName, asJSON: true), on: window) { files in
            chosen(files.first)
        }
    }

    /// An open panel for one file, as a sheet on `window`.
    package func chooseImportSource(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        panels.choose(.openFile, on: window) { files in
            chosen(files.first)
        }
    }

    /// An open panel for one picture (images only), as a sheet on `window`.
    package func choosePicture(on window: NSWindow?, chosen: @escaping @MainActor (URL?) -> Void) {
        panels.choose(.openPicture, on: window) { files in
            chosen(files.first)
        }
    }
}
