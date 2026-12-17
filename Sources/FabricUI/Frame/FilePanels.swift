package import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricPlatform

/// The open or save panel a form or the composer asks for (`FilePanels`).
nonisolated package enum FilePanelKind: Sendable, Equatable {
    /// A save panel offering `suggestedName`, which can make new folders: a key export, Export Logs.
    case save(suggestedName: String, asJSON: Bool = false)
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

    /// The kind's name in the log, which never holds a file name.
    var logName: String {
        switch self {
        case .save: "save"
        case .openFile: "open file"
        case .openPicture: "open picture"
        case .openFiles(let visual): visual ? "open photos" : "open files"
        }
    }

    /// Whether an open panel of this kind offers pictures alone (`PictureTypes.chooserTypes`): Choose Photo… does. A
    /// value rather than a panel, so a test reads it without making one.
    package var offersPicturesOnly: Bool {
        switch self {
        case .openPicture: true
        case .save, .openFile, .openFiles: false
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
    /// Runs the file chooser and answers the files chosen. The system chooser presents an AppKit sheet.
    private let sheet: @MainActor (FilePanelKind, NSWindow, @escaping @MainActor ([URL]) -> Void) -> Void
    /// Whether a chooser with no visible panel can answer for a hidden window.
    private let acceptsHiddenWindow: Bool

    /// Panels that `sheet` runs, each on a window that is on screen.
    package init(sheet: @escaping @MainActor (FilePanelKind, NSWindow, @escaping @MainActor ([URL]) -> Void) -> Void) {
        self.init(acceptsHiddenWindow: false, sheet: sheet)
    }

    /// Configures whether this chooser needs the window to be visible.
    private init(acceptsHiddenWindow: Bool, sheet: @escaping @MainActor (FilePanelKind, NSWindow, @escaping @MainActor ([URL]) -> Void) -> Void) {
        self.acceptsHiddenWindow = acceptsHiddenWindow
        self.sheet = sheet
    }

    /// AppKit's panels.
    package static let system = FilePanels(sheet: FilePanels.runAsSheet(_:on:chosen:))

    /// No panel at all: a test copy's stand-in (`FileChoiceSource.folder`). An open request answers the files of
    /// `folder` sorted by name (only the first for a kind that takes one file), a save request answers `folder` with the
    /// suggested name, and each answer is logged. Whatever asked then reads or writes that file as it would the user's
    /// choice.
    package static func folder(_ folder: URL) -> FilePanels {
        FilePanels(acceptsHiddenWindow: true) { kind, _, chosen in
            let files = Self.answer(kind, from: folder)
            Log.ui.info("the suite's file chooser answered a \(kind.logName, privacy: .public) request with \(files.count, privacy: .public) files from its folder")
            chosen(files)
        }
    }

    /// The answer a request of `kind` gets from `folder` without a panel: the folder's visible regular files sorted by
    /// name for an open (the first alone for a one-file kind), the suggested name in the folder for a save.
    package static func answer(_ kind: FilePanelKind, from folder: URL) -> [URL] {
        switch kind {
        case .save(let suggestedName, _):
            return [folder.appending(path: suggestedName, directoryHint: .notDirectory)]
        case .openFile, .openPicture, .openFiles:
            let listed = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)) ?? []
            let files = listed.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
            return kind.allowsMultipleSelection ? files : Array(files.prefix(1))
        }
    }

    /// Runs the chooser for `window` and reports the files chosen. Real panels need a visible window. The suite's
    /// folder chooser can answer for a hidden window because it shows no panel.
    package func choose(_ kind: FilePanelKind, on window: NSWindow?, chosen: @escaping @MainActor ([URL]) -> Void) {
        guard let window, acceptsHiddenWindow || window.isVisible else {
            Log.ui.notice("a \(kind.logName, privacy: .public) request came with no window on screen: nothing chosen")
            chosen([])
            return
        }
        let opener = window.firstResponder as? NSView
        sheet(kind, window) { [weak window, weak opener] files in
            if files.isEmpty, let window, let opener, FormKit.window(of: opener) === window,
               !opener.isHiddenOrHasHiddenAncestor, (opener as? NSControl)?.isEnabled != false {
                window.makeFirstResponder(opener)
            }
            chosen(files)
        }
    }

    /// AppKit's panel of `kind` as a sheet on `window` (`NSSavePanel.beginSheetModal(for:completionHandler:)`).
    private static func runAsSheet(_ kind: FilePanelKind, on window: NSWindow, chosen: @escaping @MainActor ([URL]) -> Void) {
        let (panel, filter) = Self.panel(kind)
        let reveal = (window as? SheetWindow)?.hideForNativePanel()
        let finish: (NSApplication.ModalResponse) -> Void = { response in
            MainActor.assumeIsolated {
                reveal?()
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
        case .save(let suggestedName, let asJSON):
            let panel = NSSavePanel()
            if asJSON {
                panel.allowedContentTypes = JSONFileTypes.chooserTypes
            }
            panel.nameFieldStringValue = suggestedName
            panel.canCreateDirectories = true
            return (panel, nil)
        case .openFile, .openPicture, .openFiles:
            let panel = NSOpenPanel()
            panel.canChooseDirectories = false
            panel.allowsMultipleSelection = kind.allowsMultipleSelection
            if kind.offersPicturesOnly {
                panel.allowedContentTypes = PictureTypes.chooserTypes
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

/// Where the app's requests for a file are answered: AppKit's panels in every production bundle, a folder in a test copy
/// started with `FABRIC_SUITE_CHOOSE=<folder>` (`AppLaunchOptions`), so an acceptance row chooses and saves files
/// without a panel the owner would see.
nonisolated package enum FileChoiceSource: Sendable, Equatable {
    /// AppKit's open and save panels, each a sheet on the window that asked.
    case panels
    /// No panel: the files of this folder (`FilePanels.folder`).
    case folder(URL)

    /// The panels this source runs.
    @MainActor
    package var panels: FilePanels {
        switch self {
        case .panels: .system
        case .folder(let folder): .folder(folder)
        }
    }
}
