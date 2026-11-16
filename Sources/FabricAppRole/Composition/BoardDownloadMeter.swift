package import FabricAPI
internal import FabricCore
package import FabricMedia
package import FabricNet

/// The process's transfer board as the media repositories watch their downloads (hostile-input audit B4): the counts
/// of bytes written that FabricNet's `TransferProgressBoard` publishes for a download, the first at once and then at
/// most ten a second, its resumed part included, handed on until the repository's bound is passed
/// (`ReceivedMediaBounds`). One per process, over the request coordinator every account's downloads go through.
///
/// ```swift
/// let meter = BoardDownloadMeter(board: coordinator.progress)
/// SharedMedia(census: environment.resources, meter: meter)
/// ```
nonisolated package struct BoardDownloadMeter: DownloadMeter {
    /// The coordinator's board.
    private let board: TransferProgressBoard

    /// The meter over `board`.
    package init(board: TransferProgressBoard) {
        self.board = board
    }

    /// Reads the board's counts for `transfer` until `passes` answers true; false once the calling task is cancelled,
    /// which ends the board's stream.
    package func watch(_ transfer: TransferID, until passes: @escaping @Sendable (Int64) -> Bool) async -> Bool {
        for await progress in board.progress(of: transfer) where passes(progress.completedBytes) {
            return true
        }
        return false
    }
}
