package import FabricAPI
package import FabricCore
import FabricJSON
import Foundation

/// Uploads and downloads with progress (ES 1.3.8): the same admission, credentials, deadlines and
/// classification as every request, on the transfer session, with idle-only deadlines (`.transfer`: 60 s
/// without a byte in either direction, no total limit) and byte progress on the board.
extension RequestCoordinator: TransferSender {
    /// Streams a staged file. Repeating an upload to a created media ID is idempotent, and
    /// `M_CANNOT_OVERWRITE_MEDIA` on that ID means an earlier attempt already stored it (backbone 4.5).
    package func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        let size = Knowledge<Int64>.known(Int64(clamping: Self.stagedSize(of: request.operation)))
        let target = TransferTarget(id: progress, expected: size)
        defer { self.progress.endTransfer(progress) }
        switch request.operation {
        case .toCreated(let endpoint):
            let prepared = PreparedRequest(endpoint, scope: request.scope, options: request.options, negativeKey: nil)
                .reporting(target)
            let uri = try Self.mxc(server: endpoint.serverName, mediaId: endpoint.mediaId)
            do {
                let answer = try await perform(prepared, attempt: 1)
                finishProgress(of: target)
                return UploadReceipt(uri: uri, serverDate: Self.serverDate(of: answer.response))
            } catch .rejected(.cannotOverwriteMedia, _) {
                finishProgress(of: target)
                return UploadReceipt(uri: uri, serverDate: .unknown(.notReportedByServer))
            }
        case .direct(let endpoint):
            let prepared = PreparedRequest(endpoint, scope: request.scope, options: request.options, negativeKey: nil)
                .reporting(target)
            let received = try await attempt(endpoint, request: prepared, attempt: 1)
            finishProgress(of: target)
            return UploadReceipt(uri: received.value.contentUri, serverDate: received.serverDate)
        }
    }

    /// Downloads into a temporary file beside the destination, then renames it into place, so the destination
    /// is either absent or complete. tuwunel serves no ranges (E11), so an interrupted download restarts.
    package func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID)
        async throws(NetworkFailure) -> DownloadReceipt
    {
        let directory = target.destination.deletingLastPathComponent()
        let temporary = directory.appending(
            path: ".\(target.destination.lastPathComponent).\(TraceID.random().description).download",
            directoryHint: .notDirectory)
        let transfer = TransferTarget(id: progress, expected: .unknown(.notYetLoaded))
        defer {
            self.progress.endTransfer(progress)
            try? FileManager.default.removeItem(at: temporary)
        }
        let prepared = PreparedRequest(download: request, file: temporary, transfer: transfer)
        let answer = try await perform(prepared, attempt: 1)
        guard case .source(let source) = answer.response.body else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        do {
            try? FileManager.default.removeItem(at: target.destination)
            try FileManager.default.moveItem(at: temporary, to: target.destination)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        self.progress.recordTransfer(
            TransferProgress(completedBytes: Int64(source.byteCount), totalBytes: .known(Int64(source.byteCount))),
            of: progress, publication: .final)
        return DownloadReceipt(
            file: target.destination, byteCount: UInt64(source.byteCount),
            contentType: answer.response.headers.value(of: "Content-Type"), serverDate: Self.serverDate(of: answer.response))
    }

    /// Publishes the final progress of a finished upload.
    private func finishProgress(of target: TransferTarget) {
        if case .known(let size) = target.expected {
            progress.recordTransfer(TransferProgress(completedBytes: size, totalBytes: .known(size)), of: target.id, publication: .final)
        }
    }

    /// The staged file's size.
    private static func stagedSize(of operation: UploadOperation) -> UInt64 {
        switch operation {
        case .toCreated(let endpoint): endpoint.file.byteCount
        case .direct(let endpoint): endpoint.file.byteCount
        }
    }

    /// The content URI of a created media ID.
    private static func mxc(server: ServerName, mediaId: String) throws(NetworkFailure) -> MxcUri {
        do {
            return try MxcUri("mxc://\(server.rawValue)/\(mediaId)")
        } catch {
            throw .localFault(.unbuildableRequest(.invalidURL))
        }
    }
}

/// The upload size check of ES 1.3.8, which the uploading intent step runs before any byte is sent (C91).
package enum UploadPreflight {
    /// Whether `file` fits the server's `m.upload.size`; an unknown limit lets the server's 413 decide.
    package static func check(_ file: StagedFile, against config: Knowledge<MediaConfig>) -> UploadFit {
        guard case .known(let config) = config, let limit = config.uploadSize, file.byteCount > UInt64(clamping: max(limit, 0))
        else {
            return .fits
        }
        return .tooLarge(.rejected(.tooLarge, status: 413))
    }
}

/// The answer of the upload preflight.
package enum UploadFit: Sendable, Equatable {
    /// Send it.
    case fits
    /// Fail the step with this failure; no byte is sent.
    case tooLarge(NetworkFailure)
}
