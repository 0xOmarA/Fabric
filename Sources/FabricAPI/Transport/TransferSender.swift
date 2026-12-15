package import FabricCore
package import Foundation

/// Uploads and downloads with progress (declared in FabricAPI, implemented by FabricNet).
package protocol TransferSender: Sendable {
    /// Streams a staged file to a created media ID; the caller is an intent step (backbone 4.5).
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt
    /// Downloads into a file owned by the caller, installed atomically when complete. An interrupted download
    /// leaves its bytes beside the destination when the server offered `Accept-Ranges: bytes` with a strong
    /// `ETag` or a `Last-Modified` date; the next call into the same destination asks only for the rest with
    /// `Range` and `If-Range`, checks `Content-Range`, and starts over from the first byte when the server
    /// ignores the range or the representation changed (CR-W3-2, closed by W4.4). Two calls must never
    /// download into one destination at the same time.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID)
        async throws(NetworkFailure) -> DownloadReceipt
    /// How far the body of the upload running under `transfer` in this process has gone: what a cancel reads to tell
    /// whether the server may already hold the file (a body handed over whole may be stored even if the answer never
    /// comes back).
    func bodyStanding(of transfer: TransferID) -> UploadBodyStanding
}

extension TransferSender {
    /// A sender that reports no running upload: test doubles whose uploads have no body in flight.
    package func bodyStanding(of transfer: TransferID) -> UploadBodyStanding {
        .notRunning
    }
}

/// How far a running upload's body has gone, as the system's networking reported it to the process (URL loading's
/// `didSendBodyData`: bytes handed to the connection; no system API says which of them the server acknowledged).
package enum UploadBodyStanding: Sendable, Equatable {
    /// No upload runs under the transfer in this process.
    case notRunning
    /// Part of the body is still to be handed over: closing the request now leaves the server without the file.
    case partlySent
    /// Every byte of the body was handed over and the server has not answered: it may already store the file.
    case wholeBodySent
}

/// The identity of one transfer in the progress board: the work that owns it and which of its files.
package struct TransferID: Sendable, Hashable {
    /// A stable text for the owning work (an intent ID in hex, or a media key hash).
    package let owner: String
    /// Which file of the owner moves.
    package let part: TransferPart

    /// The transfer of `part` of `owner`.
    package init(owner: String, part: TransferPart) {
        self.owner = owner
        self.part = part
    }
}

/// Which file of a message a transfer moves.
package enum TransferPart: Sendable, Hashable {
    /// The attachment itself.
    case original
    /// The attachment's thumbnail.
    case thumbnail
}

/// An upload the coordinator streams from a staged file.
package struct UploadRequest: Sendable, Equatable {
    /// Whose credentials and base URL.
    package let scope: RequestScope
    /// How to upload.
    package let operation: UploadOperation
    /// Priority, breaker and trace options.
    package let options: SendOptions

    /// An upload.
    package init(scope: RequestScope, operation: UploadOperation, options: SendOptions) {
        self.scope = scope
        self.operation = operation
        self.options = options
    }
}

/// The two upload endpoints.
package enum UploadOperation: Sendable, Equatable {
    /// `PUT` to a media ID created with `createContent`; repeating it with the same ID is idempotent.
    case toCreated(UploadContentToMXC)
    /// `POST` that makes the server allocate the ID; used only when the server does not know `create`.
    case direct(UploadContent)
}

/// What an upload produced.
package struct UploadReceipt: Sendable, Hashable {
    /// The content URI the bytes now live at.
    package let uri: MxcUri
    /// The response's `Date` header (homeserver clock).
    package let serverDate: Knowledge<ServerInstant>

    /// A receipt for `uri`.
    package init(uri: MxcUri, serverDate: Knowledge<ServerInstant>) {
        self.uri = uri
        self.serverDate = serverDate
    }
}

/// A download the coordinator streams into a file.
package struct DownloadRequest: Sendable, Hashable {
    /// Whose credentials and base URL.
    package let scope: RequestScope
    /// What to download, built by the media locator only.
    package let download: MediaDownload
    /// Priority, breaker and trace options.
    package let options: SendOptions
    /// The most the download may hold: the server's advertised upload limit when known (`ResponseBounds`).
    package let limit: DownloadLimit
    /// A reader may open this file while the tile's download is waiting for a slot.
    package let opening: DownloadOpening?

    /// A download of at most `limit`.
    package init(
        scope: RequestScope, download: MediaDownload, options: SendOptions,
        limit: DownloadLimit = .unadvertised, opening: DownloadOpening? = nil
    ) {
        self.scope = scope
        self.download = download
        self.options = options
        self.limit = limit
        self.opening = opening
    }
}

/// The server's limit on what one download may hold (hostile-input audit A11): nobody can have uploaded more than the
/// server's `m.upload.size`, so an answer longer than that (and a little slack) is not the file.
package enum DownloadLimit: Sendable, Hashable {
    /// The server advertised `m.upload.size` of this many bytes.
    case advertised(bytes: Int64)
    /// The server advertised none, or its media configuration is not known yet: FabricNet's own ceiling applies.
    case unadvertised

    /// The limit `config` advertises, `unadvertised` when it states none or is unknown.
    package init(_ config: Knowledge<MediaConfig>) {
        switch config {
        case .known(let config): self = config.uploadSize.map { .advertised(bytes: $0) } ?? .unadvertised
        case .confirmedAbsent, .unknown, .unavailable: self = .unadvertised
        }
    }
}

/// Where a download ends up: a file the caller owns, in a folder it chose, written through a temporary
/// file and an atomic rename.
package struct DownloadTarget: Sendable, Hashable {
    /// The final file.
    package let destination: URL

    /// A download into `destination`.
    package init(destination: URL) {
        self.destination = destination
    }
}

/// What a download produced.
package struct DownloadReceipt: Sendable, Hashable {
    /// The finished file.
    package let file: URL
    /// The size of the file in bytes.
    package let byteCount: UInt64
    /// The `Content-Type` the server declared, if it sent one.
    package let contentType: String?
    /// The response's `Date` header (homeserver clock).
    package let serverDate: Knowledge<ServerInstant>

    /// A receipt for the finished `file`.
    package init(file: URL, byteCount: UInt64, contentType: String?, serverDate: Knowledge<ServerInstant>) {
        self.file = file
        self.byteCount = byteCount
        self.contentType = contentType
        self.serverDate = serverDate
    }
}
