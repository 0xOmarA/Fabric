package import FabricAPI
internal import FabricCore
package import FabricNet
package import FabricPresentation

/// The process's transfer board as the media viewer reads an original's download (ES 1.3.8, DESIGN C71): the counts
/// FabricNet's `TransferProgressBoard` publishes for a transfer, at most ten a second and the final one, handed on with
/// the size once the server said it. One per process, over the request coordinator every account's downloads go through.
///
/// ```swift
/// let downloads = BoardDownloadProgress(board: coordinator.progress)
/// MediaOpener(files: repository, mark: mark, downloads: downloads)
/// ```
nonisolated package struct BoardDownloadProgress: DownloadProgressSource {
    /// The coordinator's board.
    private let board: TransferProgressBoard

    /// The source over `board`.
    package init(board: TransferProgressBoard) {
        self.board = board
    }

    /// Hands each count the board publishes for `transfer`, starting with its latest while it runs, to `receive` until the
    /// calling task is cancelled, which ends the board's stream.
    package func forwardReceivedBytes(of transfer: TransferID, to receive: @MainActor (Int64, Int64?) -> Void) async {
        for await progress in board.progress(of: transfer) {
            let expected: Int64? =
                switch progress.totalBytes {
                case .known(let size): size
                case .unknown, .confirmedAbsent, .unavailable: nil
                }
            await receive(progress.completedBytes, expected)
        }
    }
}
