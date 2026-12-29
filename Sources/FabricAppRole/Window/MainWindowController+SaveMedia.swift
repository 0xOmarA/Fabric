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
        saveMedia(item, account: timeline.account)
    }

    /// Asks where to save `entry` of `account` (a message row's, or the Files tab's), then fetches its original and
    /// writes it there; a fetch or a write that fails is said.
    func saveMedia(_ entry: MediaItem, account: AccountKey) {
        guard let session, session.surface.key == account else {
            return
        }
        parts.chooser.chooseExportDestination(suggestedName: entry.suggestedSaveName, on: window) { [weak self, weak session] destination in
            guard let destination, let session else { return }
            self?.saveMedia(entry, to: destination, in: session)
        }
    }

    /// Fetches the original of `entry` and writes it to `destination`, the place the person chose; a fetch that failed for
    /// a reason that may pass is said with Try Again, which fetches and writes to the same place again.
    private func saveMedia(_ entry: MediaItem, to destination: URL, in owner: AccountSession) {
        // The panel and a later retry both belong to the account that offered this file.
        let opener = owner.mediaOpener
        owner.ui.spawn { [weak self, weak owner] ui in
            let file: OpenedFile
            do throws(MediaOpenFailure) {
                file = try await opener.open(entry)
            } catch {
                self?.mediaOpenFailed(error, in: ui) { [weak self, weak owner] in
                    if let owner { self?.saveMedia(entry, to: destination, in: owner) }
                }
                return
            }
            defer { file.close() }
            do {
                try Self.write(file, to: destination, marking: opener.mark)
                self?.statistics.mediaSaved += 1
                if self?.session?.ui === ui { self?.showToast(.fileSaved) }
            } catch {
                Log.media.error("a file could not be saved: \(cases: error)")
                ui.inform(L10n.mediaNotSaved(), on: self?.window)
            }
        }
    }

    /// Writes the original of `entry` of `account` at `destination`, the place a drop of the Files tab's file promise
    /// names (DESIGN.md 3.26.3): fetched as opening it fetches it, at that moment and not before, decrypted for an
    /// encrypted room into the private temporary area, copied there with the received-file mark (`ReceivedFileMark`), and
    /// the decrypted copy deleted whatever the outcome.
    /// A fetch or a write that fails is said, and the drop is told it failed.
    func writeMedia(_ entry: MediaItem, account: AccountKey, to destination: URL, finished: @escaping @Sendable (FileWriteOutcome) -> Void) {
        guard let session, session.surface.key == account, session.ui.isLive else {
            finished(.failed)
            return
        }
        let opener = session.mediaOpener
        session.ui.spawn { [weak self] ui in
            let file: OpenedFile
            do throws(MediaOpenFailure) {
                file = try await opener.open(entry)
            } catch {
                self?.mediaOpenFailed(error, in: ui)
                finished(.failed)
                return
            }
            defer { file.close() }
            do {
                try Self.write(file, to: destination, marking: opener.mark)
                self?.statistics.mediaDraggedOut += 1
                finished(.written)
            } catch {
                Log.media.error("a dragged file could not be written: \(cases: error)")
                ui.inform(L10n.mediaNotSaved(), on: self?.window)
                finished(.failed)
            }
        }
    }

    /// Writes the bytes of `file` to `destination`, replacing the file there, which the save panel asked about, marked as
    /// received (`ReceivedFileMark`, hostile-input audit A5). The bytes are copied into a folder of the system's
    /// item-replacement area on the destination's volume and marked there, and only then take the destination's place in
    /// one step: a copy that fails (a full disk, a file that went) or a file that cannot take the mark leaves the earlier
    /// file whole, and nothing received lies at the destination without the mark. The folder goes either way.
    static func write(_ file: OpenedFile, to destination: URL, marking mark: ReceivedFileMark) throws {
        let manager = FileManager.default
        let folder = try manager.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? manager.removeItem(at: folder) }
        let copy = folder.appending(path: destination.lastPathComponent, directoryHint: .notDirectory)
        switch file.plaintext {
        case .memory(let data):
            try data.write(to: copy)
        case .cacheFile, .temporary:
            guard let source = file.url else {
                throw CocoaError(.fileNoSuchFile)
            }
            try manager.copyItem(at: source, to: copy)
        }
        try mark.apply(to: copy)
        if manager.fileExists(atPath: destination.path(percentEncoded: false)) {
            _ = try manager.replaceItemAt(destination, withItemAt: copy)
        } else {
            try manager.moveItem(at: copy, to: destination)
        }
    }
}
