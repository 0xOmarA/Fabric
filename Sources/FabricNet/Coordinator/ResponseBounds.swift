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
/// | Kind | Bytes |
/// | --- | --- |
/// | `/sync` (spills to disk above 4 MiB) | 256 MiB |
/// | a computed answer held in memory (the skeleton, a bootstrap chunk, `/state` of a large room) | 256 MiB |
/// | any other answer (`/messages`, `/context`, `/members`, `/hierarchy`, errors) | 64 MiB |
/// | discovery, login probes and token answers | 1 MiB |
/// | the answer to an upload | 1 MiB |
/// | a download, to a file or read into memory (a media read of `.transfer` profile) | the server's advertised `m.upload.size` + 1 MiB; 4 GiB when it advertises none, its facts are not known yet, or it advertises zero or less |
///
/// A caller narrows one request's bound with `SendOptions.answerLimit` (an agent's attachment read: 4 MiB), never
/// widens it.
///
/// The total of every kind is its first-byte deadline (`TimeoutProfile`) plus the time the largest answer it accepts,
/// and an upload's own body, take at 20 KiB/s, the slowest link on which a flowing answer must still complete (C82: an
/// initial sync over a 20 KB/s link completes, and a total-duration timeout must never cut a body that keeps flowing).
/// So a slow but real answer is never cut, and a trickle ends: a standard read after 30 s + 55 min, a `/sync` after its
/// first-byte deadline + 3 h 38 min.
///
/// The sizes stand well above what real servers send: the first sync of the large account the performance rows use
/// (`LargeAccount`, I3) is tens of megabytes, a `/messages` page of 100 events at the federation limit of 64 KiB each is
/// 6.4 MiB, and `/members` of a room of 100,000 members is about 30 MiB. A download can never be larger than the
/// server lets anyone upload, plus the headers' slack.
enum ResponseBounds {
    /// One mebibyte.
    static let mebibyte = 1 << 20

    /// The bound of a body with no other kind: 64 MiB.
    static let standardBytes = 64 * mebibyte
    /// A `/sync` body: 256 MiB.
    static let syncBytes = 256 * mebibyte
    /// A computed answer held in memory: 256 MiB.
    static let computedBytes = 256 * mebibyte
    /// A small answer (discovery, tokens, the answer to an upload): 1 MiB.
    static let smallBytes = mebibyte
    /// A download when the server advertises no upload limit: 4 GiB.
    static let unadvertisedDownloadBytes = 4 * 1024 * mebibyte
    /// What a download may hold beyond the advertised upload limit.
    static let downloadSlack = mebibyte
    /// The slowest link on which a flowing exchange must still complete, in bytes a second (C82).
    static let slowestLinkBytesPerSecond = 20 * 1024

    /// The bound of a request with `profile` and `effect` whose answer goes to `destination`; `limit` is a download's,
    /// `sent` the bytes of the request's own body, `caller` what the caller narrowed it to.
    static func bound(
        profile: TimeoutProfile, destination: DestinationRule, download limit: DownloadLimit?, sent: Int = 0, effect: EffectClass = .read,
        caller: AnswerLimit = .kindBound
    ) -> ResponseBound {
        let kind: Int =
            switch (destination, profile, effect) {
            case (.file, _, _), (.memory, .transfer, .read): downloadBytes(limit ?? .unadvertised)
            case (.spillSync, _, _): syncBytes
            case (.memory, .longPoll, _), (.memory, .computed, _): computedBytes
            case (.memory, .transfer, .idempotentWrite), (.memory, .transfer, .nonIdempotentWrite), (.memory, .discovery, _),
                (.memory, .tokenRotation, _):
                smallBytes
            case (.memory, .standard, _): standardBytes
            }
        let bytes: Int =
            switch caller {
            case .kindBound: kind
            case .atMost(let most): min(kind, max(most, 0))
            }
        return ResponseBound(bytes: bytes, total: profile.firstByteDeadline + slowestLinkTime(of: max(sent, 0) &+ bytes))
    }

    /// How long `bytes` take on the slowest link, in whole seconds rounded up.
    static func slowestLinkTime(of bytes: Int) -> Duration {
        .seconds(bytes / slowestLinkBytesPerSecond + (bytes % slowestLinkBytesPerSecond == 0 ? 0 : 1))
    }

    /// The largest download under `limit`: an advertised limit of zero or less is no limit the server can mean, so it
    /// takes the fallback as an unknown one does, never a bound of the slack alone.
    static func downloadBytes(_ limit: DownloadLimit) -> Int {
        switch limit {
        case .advertised(let bytes) where bytes > 0: min(Int(clamping: bytes), Int.max - downloadSlack) + downloadSlack
        case .advertised, .unadvertised: unadvertisedDownloadBytes
        }
    }
}
