internal import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricPresentation
internal import FabricStrings
internal import FabricUI
internal import Foundation
internal import os

/// Save to File… (DESIGN.md C42): a picture's, video's, audio's or file's original, saved where the user chooses in the
/// system's save panel (the app's file chooser, a stand-in in tests), as a sheet on the window. The original is fetched as
/// opening it fetches it (authenticated, decrypted for an encrypted room into a private temporary file that is deleted
/// once copied), only after a place was chosen.
extension MainWindowController {
    /// Asks where to save `item` of `timeline`'s account, then fetches its original and writes it there; a fetch or a
    /// write that fails is said.
    func saveMedia(_ item: MediaItem, in timeline: TimelineKey) {
        saveMedia(GalleryEntry(item), account: timeline.account)
    }

    /// Asks where to save `entry` of `account` (a message row's, or the Files tab's), then fetches its original and
    /// writes it there; a fetch or a write that fails is said.
    func saveMedia(_ entry: GalleryEntry, account: AccountKey) {
        guard let session, session.surface.key == account else {
            return
        }
        let opener = session.mediaOpener
        let ui = session.ui
        parts.chooser.chooseExportDestination(suggestedName: entry.saveName, on: window) { [weak self, weak ui] destination in
            guard let destination, let ui else {
                return
            }
            ui.spawn { [weak self] ui in
                let file: OpenedFile
                do throws(MediaOpenFailure) {
                    file = try await opener.open(entry)
                } catch {
                    self?.mediaOpenFailed(error, in: ui)
                    return
                }
                defer { file.close() }
                do {
                    try Self.write(file, to: destination, marking: opener.mark)
                    self?.statistics.mediaSaved += 1
                } catch {
                    Log.media.error("a file could not be saved: \(cases: error)")
                    ui.inform(L10n.mediaNotSaved(), on: self?.window)
                }
            }
        }
    }

    /// Writes the bytes of `file` to `destination`, replacing the file there, which the save panel asked about, and marks
    /// it as received (`ReceivedFileMark`, hostile-input audit A5): a file that cannot take the mark is removed again, so
    /// nothing received lies where the person or another app opens it without the mark.
    static func write(_ file: OpenedFile, to destination: URL, marking mark: ReceivedFileMark) throws {
        let manager = FileManager.default
        if case .memory(let data) = file.plaintext {
            try data.write(to: destination, options: .atomic)
        } else {
            guard let source = file.url else {
                throw CocoaError(.fileNoSuchFile)
            }
            if manager.fileExists(atPath: destination.path) {
                try manager.removeItem(at: destination)
            }
            try manager.copyItem(at: source, to: destination)
        }
        do throws(MediaStorageFailure) {
            try mark.apply(to: destination)
        } catch {
            try? manager.removeItem(at: destination)
            throw error
        }
    }
}
