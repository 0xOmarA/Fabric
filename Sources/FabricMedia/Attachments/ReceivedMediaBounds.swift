package import FabricProtocol

/// The one table of how much a received picture or file may cost this Mac (hostile-input audit B4, B5, C11): what a
/// download may write to disk, what a decode may allocate, and what an animation may make the app read, whatever the
/// sender declared and whatever the server serves.
///
/// | What | Bound | When it is passed |
/// | --- | --- | --- |
/// | a download whose message declares its size (`info.size`) | the declared size + an eighth of it, at least 64 KiB more | the download is cut, its bytes deleted, nothing cached; the person is told the file is larger than its message said |
/// | a download Fabric makes without asking that declares no size (avatars, server and sender thumbnails, link previews) | 8 MiB | the same, and the picture is not shown |
/// | a download the person asked for that declares no size | none here; the request layer's own limit for a download | — |
/// | a picture decoded | 200 MP (`ImageDecoder.pixelCap`), read from its header before any pixel; a picture whose header states no size is not decoded | not decoded; shown as a file |
/// | Copy Image | 50 MP copied, a larger picture scaled down to it; the decode bound above first | nothing copied; the person is told |
/// | an animation | 1,000 frames | shown as its first frame, still; no frame after the first is read |
///
/// The byte bounds are checked while bytes arrive, from the counts of bytes written that the request layer publishes for
/// the download (`DownloadMeter`: the first at once, then at most ten a second), and again, exactly, on the finished
/// file. So a download stops within one count of passing its bound: on disk at most the bound and what arrives in a
/// tenth of a second, then nothing. They sit below the request layer's own limit for any
/// download (the server's advertised upload size and a mebibyte, `answers-have-bounds`), which stays the ceiling of a
/// download that declares nothing.
///
/// An encrypted attachment's ciphertext is exactly as long as its plaintext (AES-CTR), so the declared size bounds both.
///
/// ```swift
/// let bound = ReceivedMediaBounds.download(for: .userAction(declared: .valid(try ByteCount(500_000))))
/// bound.isPassed(byWritten: 40_000_000)   // true
/// ```
package enum ReceivedMediaBounds {
    /// What a download may hold beyond the size its message declares, at least: 64 KiB.
    package static let declaredSlackFloor: Int64 = 64 << 10
    /// The fraction of the declared size a download may hold beyond it: an eighth.
    package static let declaredSlackDivisor: Int64 = 8
    /// The most a download Fabric makes without asking may hold when its message declares no size: 8 MiB.
    package static let undeclaredAutomaticBytes: Int64 = 8 << 20
    /// The most pixels Copy Image puts on the pasteboard: 50 MP, a 200 MB bitmap; a larger picture is scaled down to it.
    package static let copyPixels = 50_000_000
    /// The most frames an animation plays; one with more is shown as its first frame.
    package static let animationFrames = 1_000

    /// The bound of a download whose message declares `declared` bytes.
    package static func declared(_ declared: ByteCount) -> DownloadBound {
        let slack = max(declaredSlackFloor, declared.value / declaredSlackDivisor)
        return .declared(declared, allowed: declared.value + slack)
    }

    /// The bound of a download asked for with `demand`.
    package static func download(for demand: MediaDemand) -> DownloadBound {
        switch demand {
        case .automatic, .automaticUpTo(_, declared: .invalid), .automaticUpTo(_, declared: .absent):
            .undeclared(allowed: undeclaredAutomaticBytes)
        case .automaticUpTo(_, declared: .valid(let size)), .userAction(declared: .valid(let size)):
            declared(size)
        case .userAction(declared: .invalid), .userAction(declared: .absent):
            .requestLayer
        }
    }

    /// The bound of one download wanted with every demand of `demands`: the widest of theirs, so one view that may fetch
    /// more is never cut by another's narrower bound; `requestLayer` when there are none.
    package static func download(for demands: some Sequence<MediaDemand>) -> DownloadBound {
        demands.map(download(for:)).max { $0.allowedBytes < $1.allowedBytes } ?? .requestLayer
    }
}

/// How many bytes one download may write before it is cut (`ReceivedMediaBounds`).
package enum DownloadBound: Sendable, Hashable {
    /// The message declared this size; the download may hold `allowed` bytes.
    case declared(ByteCount, allowed: Int64)
    /// Nothing declared a size and Fabric fetches it without asking; the download may hold `allowed` bytes.
    case undeclared(allowed: Int64)
    /// No bound of the media's: only the request layer's own limit for a download.
    case requestLayer

    /// The most bytes allowed; `Int64.max` for `requestLayer`.
    package var allowedBytes: Int64 {
        switch self {
        case .declared(_, let allowed), .undeclared(let allowed): allowed
        case .requestLayer: .max
        }
    }

    /// Whether a download that wrote `written` bytes (a resumed part included) is past the bound.
    package func isPassed(byWritten written: Int64) -> Bool {
        written > allowedBytes
    }
}
