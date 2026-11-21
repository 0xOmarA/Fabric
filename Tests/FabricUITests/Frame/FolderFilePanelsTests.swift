import AppKit
import FabricTestScratch
import FabricTestScratchTesting
import FabricUI
import Foundation
import Testing

/// A test copy's file chooser (`FilePanels.folder`, `FABRIC_SUITE_CHOOSE`): no panel shows, an open request answers the
/// folder's files sorted by name and a save request the folder with the suggested name, so an acceptance row chooses
/// exactly the files it put there and finds what the app saved where it looks.
@MainActor
@Suite(.scratchDirectory)
struct FolderFilePanelsTests {
    /// Photos… and Files… get every visible file sorted by name; a one-file kind gets the first; a save gets the
    /// suggested name in the folder. A hidden window can use the folder chooser, and no window yields no answer.
    @Test func folderAnswersItsFilesByNameAndSavesUnderTheSuggestedName() throws {
        // Arrange
        let folder = try TestScratch.newFolder(named: "choose")
        for name in ["b.txt", "a.png", ".hidden"] {
            try Data(name.utf8).write(to: folder.appending(path: name))
        }
        try FileManager.default.createDirectory(at: folder.appending(path: "c-folder"), withIntermediateDirectories: false)
        let panels = FilePanels.folder(folder)
        let window = NSWindow(contentRect: .zero, styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        var chosen: [[String]] = []
        let take: @MainActor ([URL]) -> Void = { chosen.append($0.map(\.lastPathComponent)) }

        // Act
        panels.choose(.openFiles(visual: true), on: window, chosen: take)
        panels.choose(.openFiles(visual: false), on: window, chosen: take)
        panels.choose(.openFile, on: window, chosen: take)
        panels.choose(.openPicture, on: window, chosen: take)
        panels.choose(.save(suggestedName: "fabric-keys.txt"), on: window, chosen: take)
        panels.choose(.openFiles(visual: false), on: nil, chosen: take)
        var saved: URL?
        PanelFileChooser(panels: panels).chooseExportDestination(suggestedName: "fabric-logs.txt", on: window) { saved = $0 }

        // Assert
        #expect(!window.isVisible)
        #expect(chosen == [["a.png", "b.txt"], ["a.png", "b.txt"], ["a.png"], ["a.png"], ["fabric-keys.txt"], []])
        #expect(saved?.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL)
        #expect(saved?.lastPathComponent == "fabric-logs.txt")
    }
}
