package import FabricAPI

/// Where the byte counts of a download come from (ES 1.3.8, C71): the process's transfer board in the app
/// (`BoardDownloadProgress`), nothing in a test that does not ask. The source hands the counts to the caller's sink, as
/// `UploadProgressSource` does, so its wait for the next count is the board's tracked wait.
///
/// ```swift
/// await downloads.forwardReceivedBytes(of: transfer) { received, expected in bar.show(received, of: expected) }
/// ```
nonisolated package protocol DownloadProgressSource: Sendable {
    /// Hands each published count of the bytes received for `transfer`, and the size when the transfer knows it, to
    /// `receive`, the newest only, starting with the latest while the transfer runs, until the calling task is cancelled.
    func forwardReceivedBytes(of transfer: TransferID, to receive: @MainActor (Int64, Int64?) -> Void) async
}

/// A source that never reports a count: the viewer's bar runs without a value while the bytes arrive.
nonisolated package struct NoDownloadProgress: DownloadProgressSource {
    /// A source of nothing.
    package init() {}

    /// Reports nothing and returns.
    package func forwardReceivedBytes(of transfer: TransferID, to receive: @MainActor (Int64, Int64?) -> Void) async {}
}
