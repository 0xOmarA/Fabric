package import FabricAPI
internal import FabricCore
package import FabricNet
package import FabricPresentation

/// The process's transfer board as the window's timelines read their echoes' uploads (ES 1.3.8, DESIGN 3.11.8 and
/// 3.12.1): the counts FabricNet's `TransferProgressBoard` publishes for a file, at most ten a second and the final one,
/// handed on as the bytes sent. One per process, over the request coordinator every account's uploads go through, so an
/// echo follows its files whichever account sends them.
///
/// ```swift
/// let uploads = BoardUploadProgress(board: coordinator.progress)
/// TimelineContext(..., uploads: uploads)
/// ```
nonisolated package struct BoardUploadProgress: UploadProgressSource {
    /// The coordinator's board.
    private let board: TransferProgressBoard

    /// The source over `board`.
    package init(board: TransferProgressBoard) {
        self.board = board
    }

    /// Hands each count the board publishes for `transfer`, starting with its latest while it runs, to `receive` until the
    /// calling task is cancelled, which ends the board's stream.
    package func forwardSentBytes(of transfer: TransferID, to receive: @MainActor (Int64) -> Void) async {
        for await progress in board.progress(of: transfer) {
            await receive(progress.completedBytes)
        }
    }
}
