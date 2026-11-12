package import AppKit
internal import FabricMedia
package import UniformTypeIdentifiers

/// The open or save panel a form or the composer asks for (`FilePanels`).
nonisolated package enum FilePanelKind: Sendable, Equatable {
    /// A save panel offering `suggestedName`, which can make new folders: a key export, Export Logs.
    case save(suggestedName: String)
    /// An open panel for one file and no folders: a key import.
    case openFile
    /// An open panel for one picture and no folders, which offers the image types alone (`PictureTypes.chooserTypes`):
    /// Choose Photo… for a profile or room photo (DESIGN 3.24.2).
    case openPicture
    /// An open panel for any number of files and no folders: the composer's Photos… (`visual`: pictures and movies
    /// only) and Files….
    case openFiles(visual: Bool)

    /// Whether an open panel of this kind takes several files: Photos… and Files… do, a key import and Choose Photo…
    /// take one.
    package var allowsMultipleSelection: Bool {
        switch self {
        case .openFiles: true
        case .save, .openFile, .openPicture: false
        }
    }

    /// The types an open panel of this kind offers, none for every type: Choose Photo… offers pictures alone
    /// (`PictureTypes.chooserTypes`). A value rather than a panel, so a test reads it without making one.
    package var allowedContentTypes: [UTType] {
        switch self {
        case .openPicture: PictureTypes.chooserTypes
        case .save, .openFile, .openFiles: []
        }
    }
}

/// The system's open and save panels, each run as a sheet on the window it was asked from, never as a panel of its
/// own. Every window Fabric shows is placed on the display the run asks for before it shows (`WindowScreenPlacement`)
/// and a sheet shows on its window, so a panel shows there and nowhere else. A panel of its own (`runModal()`,
/// `begin(completionHandler:)`) is centred by AppKit on the main display as it shows: with no Fabric window key (an
/// agent driving Fabric without focus) that is the external display, and it would show there before anything could
/// move it. A window that is not on screen takes no sheet (AppKit runs a sheet begun on a hidden window as a panel of
/// its own), so with no window, or one not on screen, no panel shows and the answer is that nothing was chosen.
///
/// ```swift
/// FilePanels.system.choose(.openFile, on: FormKit.window(of: view)) { urls in
///     if let file = urls.first { take(file) }
/// }
/// ```
package struct FilePanels {
    /// Runs a panel of a kind as a sheet on a window that is on screen and answers the files chosen, none when the
    /// user cancelled: AppKit's (`runAsSheet(_:on:chosen:)`), or a test's recorder.
    private let sheet: @MainActor (FilePanelKind, NSWindow, @escaping @MainActor ([URL]) -> Void) -> Void

    /// Panels that `sheet` runs, each on a window that is on screen.
    package init(sheet: @escaping @MainActor (FilePanelKind, NSWindow, @escaping @MainActor ([URL]) -> Void) -> Void) {
        self.sheet = sheet
    }

    /// AppKit's panels.
    package static let system = FilePanels(sheet: FilePanels.runAsSheet(_:on:chosen:))

    /// Shows a panel of `kind` as a sheet on `window` and tells `chosen` the files the user chose, none when they
    /// cancelled. With no window, or one not on screen, no panel shows and `chosen` hears none at once.
    package func choose(_ kind: FilePanelKind, on window: NSWindow?, chosen: @escaping @MainActor ([URL]) -> Void) {
        guard let window, window.isVisible else {
            chosen([])
            return
        }
        sheet(kind, window, chosen)
    }

    /// AppKit's panel of `kind` as a sheet on `window` (`NSSavePanel.beginSheetModal(for:completionHandler:)`).
    private static func runAsSheet(_ kind: FilePanelKind, on window: NSWindow, chosen: @escaping @MainActor ([URL]) -> Void) {
        let (panel, filter) = Self.panel(kind)
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                withExtendedLifetime(filter) {
                    chosen(response == .OK ? Self.files(of: panel) : [])
                }
            }
        }
        panel.beginSheetModal(for: window, completionHandler: finish)
    }

    /// AppKit's panel of `kind`, with the filter of Photos… that it holds weakly as its delegate (kept until it ends).
    private static func panel(_ kind: FilePanelKind) -> (NSSavePanel, VisualFileFilter?) {
        switch kind {
        case .save(let suggestedName):
            let panel = NSSavePanel()
            panel.nameFieldStringValue = suggestedName
            panel.canCreateDirectories = true
            return (panel, nil)
        case .openFile, .openPicture, .openFiles:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = kind.allowsMultipleSelection
            if !kind.allowedContentTypes.isEmpty {
                panel.allowedContentTypes = kind.allowedContentTypes
            }
            let filter = kind == .openFiles(visual: true) ? VisualFileFilter() : nil
            panel.delegate = filter
            return (panel, filter)
        }
    }

    /// The files `panel` holds: an open panel's chosen files, a save panel's file.
    private static func files(of panel: NSSavePanel) -> [URL] {
        if let open = panel as? NSOpenPanel {
            return open.urls
        }
        return panel.url.map { [$0] } ?? []
    }
}
