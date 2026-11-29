package import Foundation
package import FabricMedia
package import FabricPresentation
package import FabricAPI
internal import FabricCore
package import FabricProtocol

/// The part of the media repository the viewers use: one subscription per open, the user's download request and
/// the file other frameworks may read.
///
/// No authenticated URL ever reaches Quick Look or AVFoundation (C92): both get a local file, a cache file for
/// plain media and a decrypted `0600` temporary file for an encrypted attachment that the viewer closes.
nonisolated package protocol MediaFiles: Sendable {
    /// Starts showing `request` for `consumer`.
    func subscribe(_ request: MediaRequest, for consumer: MediaConsumer) async -> MediaSubscription
    /// `subscribe(_:for:)` for a view that may be replaced while the call is on its way: once `standing` has ended, the
    /// subscription counts for nothing (`MediaRepository.subscribe(_:for:while:)`).
    func subscribe(_ request: MediaRequest, for consumer: MediaConsumer, while standing: SubscriptionStanding) async -> MediaSubscription
    /// Ends a subscription.
    func release(_ subscription: MediaSubscription) async
    /// The user asked for the bytes of `key`.
    func requestDownload(_ key: MediaResourceKey) async
    /// A readable local file of cached bytes, for AVFoundation or Quick Look.
    func open(_ media: CachedMedia) async throws(MediaFailure) -> Plaintext
    /// That file under `name` with the extension of the type its bytes are, alone in a folder of its own.
    func open(_ media: CachedMedia, named name: SafeFileName) async throws(MediaFailure) -> Plaintext
    /// The server's media endpoints: whether it can give an animated thumbnail (v1.11 or later) decides where a picture
    /// that may move plays from (DESIGN C42).
    var endpointGeneration: MediaEndpointGeneration { get async }
}

extension MediaFiles {
    /// Not known: a source without a server (a test's) is read as one that answers animated thumbnails.
    package var endpointGeneration: MediaEndpointGeneration {
        get async { .unknown }
    }
}

/// The account's media repository serves the viewers.
extension MediaRepository: MediaFiles {}

/// A file ready to show: its local URL and what to do when the viewer is done with it.
nonisolated package struct OpenedFile: Sendable {
    /// What the entry is.
    package let kind: MediaKind
    /// The name to show in the viewer's title.
    package let title: String
    /// The readable plaintext; the viewer closes it when it is finished.
    package let plaintext: Plaintext

    /// A file of `kind` titled `title` whose bytes are `plaintext`.
    package init(kind: MediaKind, title: String, plaintext: Plaintext) {
        self.kind = kind
        self.title = title
        self.plaintext = plaintext
    }

    /// The local file of the plaintext, when it has one.
    package var url: URL? {
        switch plaintext {
        case .cacheFile(let url): url
        case .temporary(let file): file.url
        case .memory: nil
        }
    }

    /// Releases the plaintext: a temporary file is deleted, a cache file stays.
    package func close() {
        plaintext.close()
    }
}

/// How opening an entry failed; each case says what to tell the user.
nonisolated package enum MediaOpenFailure: Error, Sendable, Equatable {
    /// The message names no source.
    case noSource
    /// The attachment cannot be decrypted.
    case undecryptable(MediaKeyOrDecryptionFailure)
    /// The repository could not provide the file: network, size, hash, storage.
    case unavailable(MediaFailure)
    /// The subscription ended without a file.
    case interrupted
    /// The repository returned bytes in memory, which no viewer can read as a file.
    case notAFile
    /// The file could not be marked as received (its quarantine mark), so it is handed to nobody.
    case unmarked
    /// The file is web content (SVG, HTML and the like), which no viewer is given: Quick Look would render it with a web
    /// engine.
    case webContent
}

/// What to tell the user about a failure to open: one text per distinct cause, so a network error never reads as a
/// damaged file and a hash mismatch never as a full disk (MEDIA-03).
nonisolated extension MediaOpenFailure {
    /// The explanation shown with the failure.
    package var explanation: String {
        switch self {
        case .noSource: MediaStrings.openNoFile
        case .undecryptable: MediaStrings.openCannotDecrypt
        case .interrupted, .notAFile, .unmarked: MediaStrings.openFailed
        case .webContent: MediaStrings.openWebContent
        case .unavailable(let failure): Self.explanation(of: failure)
        }
    }

    /// The explanation of a repository failure.
    private static func explanation(of failure: MediaFailure) -> String {
        switch failure {
        case .network(.rejected(.notFound, status: _)): MediaStrings.openGone
        case .network: MediaStrings.openNetwork
        case .tooLarge: MediaStrings.openTooLarge
        case .notYetUploaded, .awaitingUserAction: MediaStrings.openNotReady
        case .hashMismatch: MediaStrings.openDamaged
        case .decryptionFailed: MediaStrings.openCannotDecrypt
        case .storage: MediaStrings.openStorage
        case .unsupportedFormat, .tooManyPixels, .largerThanAllowed(.undeclared), .largerThanAllowed(.requestLayer): MediaStrings.openFailed
        case .largerThanAllowed(.declared): MediaStrings.openLargerThanDeclared
        }
    }

    /// What Copy Image tells the person when it could not decode the picture it fetched: too large for a picture with
    /// more pixels than Fabric decodes (`ImageDecoder.decodeOriginal`), the open's own text otherwise.
    package static func copyExplanation(of failure: MediaFailure) -> String {
        switch failure {
        case .tooManyPixels: MediaStrings.copyTooLarge
        default: explanation(of: failure)
        }
    }
}

/// Fetches the original of a gallery entry for the viewers (ES 1.5.4): subscribes at user priority, asks for the
/// bytes past the automatic limits, waits for the cached file or a typed failure, and turns the cache entry into
/// a readable local file.
///
/// ```swift
/// let opener = MediaOpener(files: repository, mark: ReceivedFileMark(server: server, clock: { echoClock.now() }))
/// let file = try await opener.open(entry)
/// ```
///
/// Every file it hands out carries the received-file mark (`ReceivedFileMark`), written before anyone reads it: Quick
/// Look's Open With and a copy made from it (Save…, a drag, a share) give another app nothing unmarked. A file that
/// cannot be marked is handed to nobody.
package struct MediaOpener: Sendable {
    /// The repository.
    private let files: any MediaFiles
    /// The mark every handed-out file carries.
    package let mark: ReceivedFileMark
    /// Where the byte counts of an original's download come from, for the viewer's bar.
    private let downloads: any DownloadProgressSource
    /// The account's original operations that can temporarily withhold another action on the same file.
    package let originalActivity: OriginalMediaActivity?

    /// An opener that reports byte counts and the originals currently being prepared.
    package init(
        files: any MediaFiles, mark: ReceivedFileMark, downloads: any DownloadProgressSource = NoDownloadProgress(),
        originalActivity: OriginalMediaActivity? = nil
    ) {
        self.files = files
        self.mark = mark
        self.downloads = downloads
        self.originalActivity = originalActivity
    }

    /// The local file of `entry`'s original for a viewer (Quick Look, the player): `open(_:)`, refusing web content
    /// (SVG, HTML and the like sent as an image or a file), which a viewer would render with a web engine.
    package func openToView(_ entry: GalleryEntry, progress: @escaping @MainActor (MediaViewerProgress) -> Void = { _ in }) async throws(MediaOpenFailure) -> OpenedFile {
        let file = try await open(entry, progress: progress)
        guard let url = file.url, !WebContentCheck.isWebContent(url, name: entry.fileName, declared: entry.media.info?.mimeType ?? .absent) else {
            file.close()
            throw .webContent
        }
        return file
    }

    /// The local file of `entry`'s original, marked as received; the caller closes it when done. `progress` hears how far
    /// the fetch has come (the media viewer's bar, DESIGN.md C71).
    package func open(_ entry: GalleryEntry, progress: @escaping @MainActor (MediaViewerProgress) -> Void = { _ in }) async throws(MediaOpenFailure) -> OpenedFile {
        let request: MediaRequest
        switch GalleryMediaRequests.original(of: entry) {
        case .request(let planned): request = planned
        case .noSource: throw .noSource
        case .undecryptable(let failure): throw .undecryptable(failure)
        }
        originalActivity?.begin(request.key)
        defer { originalActivity?.finish(request.key) }
        do throws(MediaOpenFailure) {
            return try await openOriginal(request, entry: entry, progress: progress)
        } catch {
            if case .unavailable(.network(.rejected(.notFound, status: _))) = error {
                originalActivity?.noteGone(request.key)
            }
            throw error
        }
    }

    /// Obtains and checks the original and finishes decryption before the caller can read the file.
    private func openOriginal(
        _ request: MediaRequest, entry: GalleryEntry, progress: @escaping @MainActor (MediaViewerProgress) -> Void
    ) async throws(MediaOpenFailure) -> OpenedFile {
        let subscription = await files.subscribe(request, for: MediaConsumer())
        // While the bytes arrive, their count goes to `progress` as a fraction of the size (C71): the repository names the
        // transfer when it starts, and a follower reads the transfer's counts until the subscription settles.
        let transfers = TrackedStream<TransferID>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let downloads = downloads
        let cached: Result<CachedMedia, MediaOpenFailure> = await withTrackedTaskGroup(in: .current, of: Void.self) { group in
            group.addTask("media.open.progress") {
                await Self.follow(transfers.stream, in: downloads, progress: progress)
            }
            let settled = await settle(subscription, key: request.key, progress: progress, transfers: transfers.continuation)
            transfers.continuation.finish()
            group.cancelAll()
            return settled
        }
        await files.release(subscription)
        let media: CachedMedia
        switch cached {
        case .success(let ready): media = ready
        case .failure(let failure): throw failure
        }
        let plaintext: Plaintext
        do {
            plaintext = try await files.open(media, named: entry.fileName)
        } catch {
            throw .unavailable(error)
        }
        // The title is the name of the file the system was handed, with the extension of what its bytes are.
        let handed: String? =
            switch plaintext {
            case .temporary(let file): file.url.lastPathComponent
            case .cacheFile, .memory: nil
            }
        let file = OpenedFile(kind: entry.kind, title: handed ?? entry.saveName, plaintext: plaintext)
        guard let url = file.url else {
            file.close()
            throw .notAFile
        }
        do throws(MediaStorageFailure) {
            try mark.apply(to: url)
        } catch {
            file.close()
            throw .unmarked
        }
        return file
    }

    /// The first state of the subscription that settles it: the cached file or a failure. A resource that waits
    /// for the user is the user's request already, so the opener asks for its bytes the first time it reports
    /// waiting, which is the order the repository's state machine expects: the request follows the waiting state.
    private func settle(
        _ subscription: MediaSubscription, key: MediaResourceKey, progress: @escaping @MainActor (MediaViewerProgress) -> Void,
        transfers: TrackedStream<TransferID>.Continuation
    ) async -> Result<CachedMedia, MediaOpenFailure> {
        var asked = false
        // Whether this open has seen the fetch move: a failure before it is one the repository kept from an earlier
        // attempt (it keeps a released failure), which the person's open, Try Again included, asks again past.
        var moved = false
        for await state in subscription.states {
            switch state {
            case .ready(.file(let media)):
                return .success(media)
            case .failed(.awaitingUserAction(let declared), _):
                guard !asked else {
                    return .failure(.unavailable(.awaitingUserAction(declared)))
                }
                asked = true
                await files.requestDownload(key)
            case .failed(let failure, _):
                guard !asked, !moved else {
                    return .failure(.unavailable(failure))
                }
                asked = true
                await files.requestDownload(key)
            case .idle, .queued:
                moved = true
                progress(.waiting)
            case .downloading(let transfer):
                moved = true
                progress(.downloading(nil))
                _ = transfers.yield(transfer)
            case .verifying, .decoding:
                moved = true
                progress(.finishing)
            case .ready(.still), .ready(.animated):
                continue
            }
        }
        return .failure(.interrupted)
    }

    /// Follows the byte counts of the first transfer `transfers` names, handing each to `progress` as a fraction, until
    /// cancelled; the repository names one transfer per original, so a later name is the same.
    private static func follow(
        _ transfers: TrackedStream<TransferID>, in downloads: any DownloadProgressSource,
        progress: @escaping @MainActor (MediaViewerProgress) -> Void
    ) async {
        for await transfer in transfers {
            await downloads.forwardReceivedBytes(of: transfer) { received, expected in
                progress(downloadFraction(received: received, expected: expected))
            }
            return
        }
    }
}
