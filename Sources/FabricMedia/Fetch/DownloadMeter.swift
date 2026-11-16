package import FabricAPI

/// The bytes a running download has written, as the request layer counts them (declared here so FabricMedia needs
/// nothing above FabricAPI; the composition adapts FabricNet's `TransferProgressBoard`, `BoardDownloadMeter`). The
/// repository cuts a download once its count passes the download's bound (`ReceivedMediaBounds`).
///
/// ```swift
/// let passed = await meter.watch(transfer) { bound.isPassed(byWritten: $0) }
/// ```
package protocol DownloadMeter: Sendable {
    /// Hands each count of bytes the download running under `transfer` has written (a resumed part included), newest
    /// only, to `passes`, and returns true once `passes` answers true. Returns false when the calling task is cancelled
    /// or the counts end first; waits for the next count otherwise, a tracked wait (backbone 3.7).
    func watch(_ transfer: TransferID, until passes: @escaping @Sendable (Int64) -> Bool) async -> Bool
}
