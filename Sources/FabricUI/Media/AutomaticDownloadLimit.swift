package import FabricMedia

/// The largest original picture Fabric downloads without the person asking (ES 1.5.6, MEDIA-05; Settings › Media's
/// automatic download limit), in an encrypted room or not: a timeline picture or gallery picture that has no thumbnail
/// to show and whose original is larger than this, or declares no size, waits for Load. Thumbnails and blurred previews
/// are not originals and always show. One limit for both kinds, so "Never" means never on every path. One instance is shared by the window's timeline and galleries, so a
/// change in Settings applies to every row and cell asked for from then on.
///
/// ```swift
/// let limit = AutomaticDownloadLimit()
/// limit.bytes = 5 * 1_048_576
/// ```
package final class AutomaticDownloadLimit {
    /// The limit by default: 5 MiB ("Up to 5 MB"; the lead's decision of 2026-11-17, was 1 MiB).
    nonisolated package static let standardBytes: Int64 = 5 * 1_048_576

    /// The limit, in bytes; 0 downloads nothing automatically. A change is told to every observer, so rows already
    /// shown follow it (a picture waiting for Load starts when the limit rises above its size).
    package var bytes: Int64 {
        didSet {
            now.set(bytes)
            guard bytes != oldValue else {
                return
            }
            observers.forEach { $0() }
        }
    }

    /// Told of each change.
    private var observers: [() -> Void] = []

    /// The limit as the media repository reads it just before a request goes out (`DownloadLimitNow`).
    package let now: DownloadLimitNow

    /// A limit of `bytes`, 5 MiB unless given.
    package init(bytes: Int64 = AutomaticDownloadLimit.standardBytes) {
        self.bytes = bytes
        now = DownloadLimitNow(bytes: bytes)
    }

    /// Calls `changed` after each change of the limit for as long as the limit lives; the observer holds what it needs
    /// weakly.
    package func observe(_ changed: @escaping () -> Void) {
        observers.append(changed)
    }
}
