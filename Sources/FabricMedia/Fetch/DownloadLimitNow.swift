internal import Synchronization

/// The automatic download limit as the person has it set now, readable from the media repository's own actor (ES 1.5.6,
/// MEDIA-05): the timeline's rows attach it to the originals they ask for without the person (`MediaRequest.following`),
/// so the repository's last look before a request goes out (`beginAttempt`) reads the limit of this moment, not the one
/// a row asked under. A row whose follow the person's new limit replaced, but whose subscription reached the
/// repository before its release did, then downloads nothing the new limit forbids.
///
/// ```swift
/// let now = DownloadLimitNow(bytes: 5 << 20)
/// now.set(0)                       // Settings › Media › Never
/// ```
package final class DownloadLimitNow: Sendable, Hashable {
    /// The limit in bytes; 0 downloads nothing without the person.
    private let value: Mutex<Int64>

    /// A limit of `bytes`.
    package init(bytes: Int64) {
        value = Mutex(bytes)
    }

    /// The limit now.
    package var bytes: Int64 {
        value.withLock { $0 }
    }

    /// Sets the limit.
    package func set(_ bytes: Int64) {
        value.withLock { $0 = bytes }
    }

    /// One limit equals only itself.
    package static func == (left: DownloadLimitNow, right: DownloadLimitNow) -> Bool {
        left === right
    }

    /// Hashes the identity.
    package func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}
