/// The largest image Fabric downloads without the user asking (ES 1.5.6, MEDIA-05; Settings › Media's automatic
/// download limit): encrypted timeline images and gallery pictures without a sender thumbnail larger than this, or
/// without a declared size, wait for the user. One instance is shared by the window's timeline and galleries, so a
/// change in Settings applies to every row and cell asked for from then on.
///
/// ```swift
/// let limit = AutomaticDownloadLimit()
/// limit.bytes = 5 * 1_048_576
/// ```
package final class AutomaticDownloadLimit {
    /// The limit ES 1.5.6 sets by default: 1 MiB.
    nonisolated package static let standardBytes: Int64 = 1_048_576

    /// The limit, in bytes; 0 downloads nothing automatically.
    package var bytes: Int64

    /// A limit of `bytes`, 1 MiB unless given.
    package init(bytes: Int64 = AutomaticDownloadLimit.standardBytes) {
        self.bytes = bytes
    }
}
