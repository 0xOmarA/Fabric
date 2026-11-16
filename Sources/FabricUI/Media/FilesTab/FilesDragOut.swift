package import AppKit
internal import UniformTypeIdentifiers

/// Dragging a file out of the Files tab, to the Finder or another app (DESIGN.md 3.26.3): the drag carries a file
/// promise, not the file. Starting a drag fetches, downloads and decrypts nothing; only when the drop asks for the file
/// does `write` fetch the original (decrypted for an encrypted room into the account's private temporary area), write it
/// at the place the drop target names with the received-file mark (`ReceivedFileMark`), and delete the decrypted copy,
/// so none stays anywhere of Fabric's. A drag that is
/// cancelled never asks, and nothing is fetched. A drag that starts while the file is still downloading writes it when it
/// arrives.
///
/// The promise is its own delegate: `NSFilePromiseProvider` holds its delegate weakly, and the drag session holds the
/// provider until the drop has asked or the drag ended.
///
/// ```swift
/// let promise = FilesFilePromise(entry: entry) { entry, destination, finished in window.writeMedia(entry, to: destination, finished: finished) }
/// collectionView.beginDraggingSession(with: [NSDraggingItem(pasteboardWriter: promise)], event: event, source: grid)
/// ```
nonisolated package final class FilesFilePromise: NSFilePromiseProvider, NSFilePromiseProviderDelegate {
    /// The file the drag carries.
    package let entry: GalleryEntry
    /// The name the drop target writes it under: the one name the card shows (`GalleryEntry.saveName`: no path, no hidden
    /// name, no direction override or invisible character).
    package let fileName: String
    /// Writes the original of an entry at a destination and says how that ended; called only when the drop asks.
    private let write: FileWriter

    /// A promise of `entry`'s original, which `write` writes when a drop asks for it.
    package init(entry: GalleryEntry, write: @escaping FileWriter) {
        self.entry = entry
        let name = entry.saveName
        fileName = name
        self.write = write
        super.init()
        let type = UTType(filenameExtension: (name as NSString).pathExtension) ?? .data
        fileType = type.identifier
        delegate = self
    }

    /// The name the drop target gives the file.
    @MainActor package func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        fileName
    }

    /// The drop asked for the file at `url`: fetch, write there, and say when it is written or why it is not.
    nonisolated package func filePromiseProvider(
        _ filePromiseProvider: NSFilePromiseProvider, writePromiseTo url: URL, completionHandler: @escaping @Sendable ((any Error)?) -> Void
    ) {
        let entry = entry
        let write = write
        MainActor.assumeIsolated {
            write(entry, url) { outcome in
                switch outcome {
                case .written: completionHandler(nil)
                case .failed: completionHandler(CocoaError(.fileWriteUnknown))
                }
            }
        }
    }

    /// The drop's request arrives on the main queue (the write starts the window's work there); the fetch runs off it.
    @MainActor package func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        .main
    }
}

/// Writes the original of an entry at a destination, starting on the main actor, and calls its last argument once
/// with how that ended.
package typealias FileWriter = @MainActor (GalleryEntry, URL, @escaping @Sendable (FileWriteOutcome) -> Void) -> Void

/// How writing a promised or shared file ended.
package enum FileWriteOutcome: Sendable, Equatable {
    /// The file is at its destination.
    case written
    /// It could not be fetched, decrypted or written; the window said why.
    case failed
}
