import FabricAPI
import FabricCore

/// The most an answer may hold and the longest its exchange may take, whatever the server does (hostile-input audit
/// A11): a server that sends an answer without end, or holds a request open by trickling a byte now and then, ends
/// the request instead of growing the app's memory or disk until macOS ends it.
///
/// An exchange whose body passes `bytes` is cancelled at once and fails as too large (`TransportErrorCode
/// .responseTooLarge`): its partial body is dropped, a download's partial file too, and the caller's loop takes the
/// failure through its usual growing pause (the sync engine's unreadable-response backoff, which reports "unreadable
/// responses" after five in a row). One that is still running at `total` after it started fails as a timeout, like its
/// first-byte and idle deadlines, which still apply inside it.
struct ResponseBound: Sendable, Equatable {
    /// The largest body accepted, in bytes.
    let bytes: Int
    /// The longest the exchange may run, from its start to its last byte.
    let total: Duration
}

/// The one table of `ResponseBound`s, by kind of request.
///
/// | Kind | Bytes | Total |
/// | --- | --- | --- |
/// | `/sync` (spills to disk above 4 MiB) | 512 MiB | first-byte deadline + 20 min |
/// | a computed answer held in memory (the skeleton, a bootstrap chunk, `/state` of a large room) | 256 MiB | first-byte deadline + 20 min |
/// | any other answer (`/messages`, `/context`, `/members`, `/hierarchy`, errors) | 64 MiB | 10 min |
/// | discovery, login probes and token answers | 1 MiB | first-byte deadline + 2 min |
/// | the answer to an upload | 1 MiB | 2 h |
/// | a download | the server's advertised `m.upload.size` + 1 MiB, else 4 GiB | 2 h |
///
/// The sizes stand well above what real servers send: the first sync of the large account the performance rows use
/// (`LargeAccount`, I3) is tens of megabytes, a `/messages` page of 100 events at the federation limit of 64 KiB each is
/// 6.4 MiB, and `/members` of a room of 100,000 members is about 30 MiB. A download can never be larger than the
/// server lets anyone upload, plus the headers' slack. The totals stand above the longest deadlines of each kind (a long
/// poll's first byte may wait up to 15 minutes, `TimeoutProfile.longPollDeadline`).
enum ResponseBounds {
    /// One mebibyte.
    static let mebibyte = 1 << 20

    /// The bound of a body with no other kind: 64 MiB.
    static let standardBytes = 64 * mebibyte
    /// A `/sync` body: 512 MiB.
    static let syncBytes = 512 * mebibyte
    /// A computed answer held in memory: 256 MiB.
    static let computedBytes = 256 * mebibyte
    /// A small answer (discovery, tokens, the answer to an upload): 1 MiB.
    static let smallBytes = mebibyte
    /// A download when the server advertises no upload limit: 4 GiB.
    static let unadvertisedDownloadBytes = 4 * 1024 * mebibyte
    /// What a download may hold beyond the advertised upload limit.
    static let downloadSlack = mebibyte

    /// The bound of a request with `profile` whose body goes to `destination`; `limit` is a download's.
    static func bound(profile: TimeoutProfile, destination: DestinationRule, download limit: DownloadLimit?) -> ResponseBound {
        switch (destination, profile) {
        case (.file, _):
            return ResponseBound(bytes: downloadBytes(limit ?? .unadvertised), total: .seconds(7_200))
        case (.spillSync, _):
            return ResponseBound(bytes: syncBytes, total: profile.firstByteDeadline + .seconds(1_200))
        case (.memory, .longPoll), (.memory, .computed):
            return ResponseBound(bytes: computedBytes, total: profile.firstByteDeadline + .seconds(1_200))
        case (.memory, .transfer):
            return ResponseBound(bytes: smallBytes, total: .seconds(7_200))
        case (.memory, .discovery), (.memory, .tokenRotation):
            return ResponseBound(bytes: smallBytes, total: profile.firstByteDeadline + .seconds(120))
        case (.memory, .standard):
            return ResponseBound(bytes: standardBytes, total: .seconds(600))
        }
    }

    /// The largest download under `limit`.
    static func downloadBytes(_ limit: DownloadLimit) -> Int {
        switch limit {
        case .advertised(let bytes): min(Int(clamping: max(bytes, 0)), Int.max - downloadSlack) + downloadSlack
        case .unadvertised: unadvertisedDownloadBytes
        }
    }
}
