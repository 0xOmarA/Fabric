package import Foundation
package import FabricMedia
package import FabricPresentation
internal import FabricCore

/// The part of the media repository the viewers use: one subscription per open, the user's download request and
/// the file other frameworks may read.
///
/// No authenticated URL ever reaches Quick Look or AVFoundation (C92): both get a local file, a cache file for
/// plain media and a decrypted `0600` temporary file for an encrypted attachment that the viewer closes.
nonisolated package protocol MediaFiles: Sendable {
    /// Starts showing `request` for `consumer`.
    func subscribe(_ request: MediaRequest, for consumer: MediaConsumer) async -> MediaSubscription
    /// Ends a subscription.
    func release(_ subscription: MediaSubscription) async
    /// The user asked for the bytes of `key`.
    func requestDownload(_ key: MediaResourceKey) async
    /// A readable local file of cached bytes, for AVFoundation or Quick Look.
    func open(_ media: CachedMedia) async throws(MediaFailure) -> Plaintext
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
}

/// What to tell the user about a failure to open: one text per distinct cause, so a network error never reads as a
/// damaged file and a hash mismatch never as a full disk (MEDIA-03).
nonisolated extension MediaOpenFailure {
    /// The explanation shown with the failure.
    package var explanation: String {
        switch self {
        case .noSource: MediaStrings.openNoFile
        case .undecryptable: MediaStrings.openCannotDecrypt
        case .interrupted, .notAFile: MediaStrings.openFailed
        case .unavailable(let failure): Self.explanation(of: failure)
        }
    }

    /// The explanation of a repository failure.
    private static func explanation(of failure: MediaFailure) -> String {
        switch failure {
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
    /// more pixels than Fabric decodes (`ImageDecoder.decodeForCopy`), the open's own text otherwise.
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
/// let opener = MediaOpener(files: repository)
/// let file = try await opener.open(entry)
/// ```
package struct MediaOpener: Sendable {
    /// The repository.
    private let files: any MediaFiles

    /// An opener over `files`.
    package init(files: any MediaFiles) {
        self.files = files
    }

    /// The local file of `entry`'s original; the caller closes it when done.
    package func open(_ entry: GalleryEntry) async throws(MediaOpenFailure) -> OpenedFile {
        let request: MediaRequest
        switch GalleryMediaRequests.original(of: entry) {
        case .request(let planned): request = planned
        case .noSource: throw .noSource
        case .undecryptable(let failure): throw .undecryptable(failure)
        }
        let subscription = await files.subscribe(request, for: MediaConsumer())
        let cached = await settle(subscription, key: request.key)
        await files.release(subscription)
        let media: CachedMedia
        switch cached {
        case .success(let ready): media = ready
        case .failure(let failure): throw failure
        }
        let plaintext: Plaintext
        do {
            plaintext = try await files.open(media)
        } catch {
            throw .unavailable(error)
        }
        let file = OpenedFile(kind: entry.kind, title: entry.name.revealForDisplay(), plaintext: plaintext)
        guard file.url != nil else {
            file.close()
            throw .notAFile
        }
        return file
    }

    /// The first state of the subscription that settles it: the cached file or a failure. A resource that waits
    /// for the user is the user's request already, so the opener asks for its bytes the first time it reports
    /// waiting, which is the order the repository's state machine expects: the request follows the waiting state.
    private func settle(_ subscription: MediaSubscription, key: MediaResourceKey) async -> Result<CachedMedia, MediaOpenFailure> {
        var asked = false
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
                return .failure(.unavailable(failure))
            case .ready(.still), .ready(.animated), .idle, .queued, .downloading, .verifying, .decoding:
                continue
            }
        }
        return .failure(.interrupted)
    }
}
