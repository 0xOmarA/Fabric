package import FabricAPI
package import FabricCore
internal import FabricCrypto
package import FabricProtocol

/// The shared state of one resource as one view sees it (ES 1.5.2); every view of the same resource and
/// target observes the same value.
///
/// Download, hash check and caching happen once per resource; decoding happens once per resource and
/// display size, so `decoding`, `ready` and a format failure belong to the view's target while the earlier
/// states are the resource's.
package enum MediaFetchState: Sendable, Equatable {
    /// Nobody wants it.
    case idle
    /// Waiting for a transfer slot.
    case queued(RequestPriority)
    /// Bytes arriving; progress is on the coordinator's board under this transfer.
    case downloading(TransferID)
    /// Hash check and decryption.
    case verifying
    /// ImageIO decode at display size.
    case decoding
    /// Decoded at the view's size, or the bytes cached for a view that asked for the file.
    case ready(DecodedMediaRef)
    /// Failed with a distinct reason and a retry rule.
    case failed(MediaFailure, MediaRetry)
}

/// When a failed fetch may run again.
///
/// `at` carries a reading of the repository's awake clock instead of the `ContinuousClock.Instant` ES 1.5.2
/// sketched: the clocks are injected (Law 14; the `ClockReading` of an `OpenedClock`, CR-W13-19), and the
/// hourly attempt budget is measured in awake time, so backoff is too; a wake is a network epoch, which
/// re-arms every waiting resource anyway.
package enum MediaRetry: Sendable, Equatable {
    /// At this instant (backoff), counted against the hourly budget.
    case at(ClockReading)
    /// On the next network epoch (wake, path change).
    case afterNetworkChange
    /// Only on explicit user action (hash mismatch, unsupported format, too large).
    case onUserAction
}

/// What content sniffing found in bytes that could not be displayed: the Uniform Type Identifier ImageIO
/// reported, or nothing it recognised. The event's declared mimetype never decides this (ES 1.5.4).
package enum DetectedType: Sendable, Hashable {
    /// A type ImageIO recognised, by identifier (for example `public.mpeg-4`).
    case uniformType(String)
    /// ImageIO recognised nothing.
    case unrecognized
}

/// Distinct failure kinds, shown distinctly (MEDIA-03): a network error never reads as "decryption failed".
package enum MediaFailure: Error, Sendable, Equatable {
    /// The request failed; the classified failure says why.
    case network(NetworkFailure)
    /// The server refused the size (`M_TOO_LARGE`).
    case tooLarge
    /// The uploader has not finished; retried after the spec's 20 s (`M_NOT_YET_UPLOADED`).
    case notYetUploaded
    /// Ciphertext SHA-256 differs from the event's hash; the file is corrupted or substituted.
    case hashMismatch
    /// The attachment cannot be decrypted (unsupported `v`, malformed key).
    case decryptionFailed(AttachmentDecryptionFailure)
    /// ImageIO cannot decode it; rendered as a file row with Quick Look.
    case unsupportedFormat(DetectedType)
    /// More pixels than the decode cap (200 MP); rendered as a file row.
    case tooManyPixels
    /// Above the automatic download limit, or never downloaded automatically (videos, files); fetched only
    /// on user action. Carries the event's declared size for the "Download (12 MB)" affordance; ES 1.5.2
    /// sketched a `ByteCount`, but a declaration may be invalid or absent, which a bare count cannot say.
    case awaitingUserAction(DeclaredByteCount)
    /// The cache directory failed (disk full, I/O); the image shows a placeholder and retries later.
    case storage(MediaStorageFailure)
    /// The server served more bytes than the download's bound (`ReceivedMediaBounds`): far more than the message
    /// declared, or more than any picture Fabric fetches without asking needs. The download was cut and its bytes
    /// deleted; fetched again only on user action, and cut at the same bound.
    case largerThanAllowed(DownloadBound)
}

/// Why an attachment cannot be opened.
package enum AttachmentDecryptionFailure: Error, Sendable, Hashable {
    /// `v` is not `v2`.
    case unsupportedVersion(String)
    /// The key's `alg` is not `A256CTR`.
    case unsupportedAlgorithm(String)
    /// The JWK `k` is not 32 bytes of Base64.
    case malformedKey
    /// The IV is not 16 bytes of Base64.
    case malformedIV
    /// The hash is not 32 bytes of Base64.
    case malformedHash
    /// The system cipher refused the key and counter (CommonCrypto failed; not expected in practice).
    case cipher

    /// The failure of a format error of FabricCrypto.
    init(_ error: AttachmentFormatError) {
        switch error {
        case .malformedKey: self = .malformedKey
        case .malformedIV: self = .malformedIV
        case .malformedHash: self = .malformedHash
        }
    }
}

/// How the media cache's storage failed.
package enum MediaStorageFailure: Error, Sendable, Hashable {
    /// No space left on the volume.
    case full
    /// Another file-system or database failure.
    case io
}
