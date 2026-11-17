internal import AppKit
internal import FabricCore
internal import FabricMedia
internal import FabricStrings
internal import FabricUI
internal import Foundation
internal import os

/// Share (DESIGN.md 3.26.3): the system's sharing services over a file's original. Building or showing the submenu
/// fetches nothing; the original is fetched as opening it fetches it (decrypted for an encrypted room) only when a chosen
/// service asks for the file, and copied under the name the card shows, with the received-file mark, into a folder of the
/// account's private temporary area,
/// which is deleted as soon as the service is done or cancelled (and with the area's other files when the account's media
/// close: sign-out, removal, the app's quit).
extension MainWindowController {
    /// The Share item over `entry` of `account`; nil while another account is shown.
    func shareMenuItem(for entry: GalleryEntry, account: AccountKey) -> NSMenuItem? {
        guard let session, session.surface.key == account else {
            return nil
        }
        let opener = session.mediaOpener
        let area = session.surface.media.temporary
        let name = entry.saveName
        let type = ReceivedFileType.identifier(of: entry.typedFileName)
        let file = SharedFile(name: name, type: type) { [weak self, weak ui = session.ui] produced in
            guard let ui, ui.isLive else {
                return produced(nil)
            }
            ui.spawn { [weak self] ui in
                let opened: OpenedFile
                do throws(MediaOpenFailure) {
                    opened = try await opener.open(entry)
                } catch {
                    self?.mediaOpenFailed(error, in: ui)
                    return produced(nil)
                }
                defer { opened.close() }
                do {
                    let shared = try Self.namedCopy(of: opened, as: name, in: area, marking: opener.mark)
                    self?.statistics.mediaShared += 1
                    produced(shared)
                } catch {
                    Log.media.error("a shared file could not be written: \(cases: error)")
                    ui.inform(L10n.mediaNotSaved(), on: self?.window)
                    produced(nil)
                }
            }
        }
        return parts.sharing.shareMenuItem(for: file)
    }

    /// A copy of `opened` named `name`, in a `0700` folder derived from a new file of `area` (`<file>.share/<name>`), so the
    /// area's sweep of its account's files deletes it with that file, and carrying the received-file mark (`mark`) before
    /// any service reads it; removing it deletes the folder and the file.
    private static func namedCopy(
        of opened: OpenedFile, as name: String, in area: TemporaryPlaintextArea, marking mark: ReceivedFileMark
    ) throws -> ProducedFile {
        let anchor = try area.create()
        let folder = anchor.url.appendingPathExtension("share")
        let manager = FileManager.default
        do {
            try manager.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            let destination = folder.appending(path: name, directoryHint: .notDirectory)
            switch opened.plaintext {
            case .memory(let data):
                guard manager.createFile(atPath: destination.path(percentEncoded: false), contents: data, attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            case .cacheFile(let source):
                try manager.copyItem(at: source, to: destination)
            case .temporary(let source):
                try manager.copyItem(at: source.url, to: destination)
            }
            try mark.apply(to: destination)
            return ProducedFile(url: destination) {
                try? manager.removeItem(at: folder)
                anchor.close()
            }
        } catch {
            try? manager.removeItem(at: folder)
            anchor.close()
            throw error
        }
    }
}
