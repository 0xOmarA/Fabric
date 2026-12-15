package import FabricAPI
internal import FabricCore
import FabricJSON
import Foundation
internal import os

/// Uploads and downloads with progress (ES 1.3.8): the same admission, credentials, deadlines and
/// classification as every request, on the transfer session, with idle-only deadlines (`.transfer`: 60 s
/// without a byte in either direction, no total limit) and byte progress on the board.
extension RequestCoordinator: TransferSender {
    /// Streams a staged file. Repeating an upload to a created media ID is idempotent, and
    /// `M_CANNOT_OVERWRITE_MEDIA` on that ID means an earlier attempt already stored it (backbone 4.5).
    package func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        let size = Knowledge<Int64>.known(Int64(clamping: Self.stagedSize(of: request.operation)))
        let target = TransferTarget(id: progress, expected: size)
        let board = self.progress
        defer {
            if Task.isCancelled {
                // How far the body had gone when the caller closed the request (the bytes URL loading took; the system
                // still delivers what it had accepted, then closes the connection).
                let sent = board.latestSent(of: progress)
                Log.network.notice("upload closed by its caller after \(sent, privacy: .public) of \(Self.stagedSize(of: request.operation), privacy: .public) bytes handed over")
            }
            board.endTransfer(progress)
        }
        switch request.operation {
        case .toCreated(let endpoint):
            let prepared = try PreparedRequest(endpoint, scope: request.scope, options: request.options, negativeKey: nil)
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
            let prepared = try PreparedRequest(endpoint, scope: request.scope, options: request.options, negativeKey: nil)
                .reporting(target)
            let received = try await attempt(endpoint, request: prepared, attempt: 1)
            finishProgress(of: target)
            return UploadReceipt(uri: received.value.contentUri, serverDate: received.serverDate)
        }
    }

    /// How far the body of the upload running under `transfer` has gone, from the counts URL loading reported.
    nonisolated package func bodyStanding(of transfer: TransferID) -> UploadBodyStanding {
        progress.bodyStanding(of: transfer)
    }

    /// Downloads into a partial file beside the destination, then renames it into place in one atomic step,
    /// so the destination always holds either its earlier content (or nothing) or the complete new body.
    ///
    /// Resume (ES 1.3.8, Law 13; CR-W3-2 closed by W4.4 through BB 10.5): when an earlier call into the same
    /// destination was interrupted after an answer that offered `Accept-Ranges: bytes` with a strong `ETag` or
    /// a `Last-Modified` date, its bytes stay in `.<name>.download` with a record of that validator
    /// (`PartialDownload`), and this call asks only for the rest: `Range: bytes=<size>-` with `If-Range`. A
    /// 206 is appended only when its `Content-Range` starts exactly at the partial file's end and runs to the
    /// representation's end; a 200 (the server ignores ranges, or `If-Range` found a changed representation)
    /// replaces the bytes from the first; a 416, or a 206 that does not continue the file, discards the bytes
    /// and asks once more for the whole body. Bytes without a usable validator, and bytes of a request the
    /// server refused, are deleted, so a later call starts clean.
    ///
    /// Still a data task, not the `URLSessionDownloadTask` and resume data ES 1.3.8 first named (BB 10.5): a
    /// data task reports the response head before any body byte, which the first-byte deadline and the epoch
    /// rule (ES 1.3.7: never cancel a request receiving bytes) depend on, and keeps a non-2xx body in memory
    /// for the classifier; and resume data lives in memory, while the caller that retries an interrupted
    /// transfer is the media fetch machine, which may retry after a wake or a relaunch. tuwunel serves no
    /// ranges (E11), so against it every interrupted download restarts; the fault proxy's `serve_ranges` is
    /// the resume oracle (ES 4.2).
    package func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID)
        async throws(NetworkFailure) -> DownloadReceipt
    {
        let partial = PartialDownload(destination: target.destination, resource: Self.resourceText(of: request))
        defer { self.progress.endTransfer(progress) }
        let start = partial.resumePoint()
        switch try await downloadAttempt(request, into: target.destination, partial: partial, start: start, progress: progress) {
        case .installed(let receipt):
            return receipt
        case .restartWholeBody:
            partial.discard()
            switch try await downloadAttempt(request, into: target.destination, partial: partial, start: .wholeBody, progress: progress) {
            case .installed(let receipt):
                return receipt
            case .restartWholeBody:
                partial.discard()
                throw .protocolViolation(.unreadable(offset: 0))
            }
        }
    }

    /// One exchange of a download from `start`: installs the completed file, or says that only a whole-body
    /// request can complete it (the server answered a continuation with 416 or with a range that does not
    /// continue the partial file). A failure leaves the partial file as `PartialDownload.settle` decides.
    private func downloadAttempt(
        _ request: DownloadRequest, into destination: URL, partial: PartialDownload, start: ResumePoint, progress: TransferID
    ) async throws(NetworkFailure) -> DownloadAttemptResult {
        let head = ResponseHeadRecord()
        let prepared = PreparedRequest(
            download: request, body: FileBodyPlan(url: partial.file, start: start.bodyStart, head: head),
            headers: start.headers,
            transfer: TransferTarget(
                id: progress, expected: .unknown(.notYetLoaded), alreadyCompleted: start.alreadyCompleted, opening: request.opening))
        let answer: SuccessAnswer
        do {
            answer = try await perform(prepared, attempt: 1)
        } catch .rejected(let kind, status: 416) {
            guard case .continuing = start else {
                partial.discard()
                throw .rejected(kind, status: 416)
            }
            return .restartWholeBody
        } catch {
            partial.settle(after: head.head, start: start, failure: error)
            throw error
        }
        guard case .source(let source) = answer.response.body, Self.completes(answer.response, start: start, size: source.byteCount)
        else {
            return .restartWholeBody
        }
        do {
            try Self.install(partial.file, at: destination)
        } catch {
            partial.discard()
            throw error
        }
        partial.forgetRecord()
        let size = Int64(source.byteCount)
        self.progress.recordTransfer(TransferProgress(completedBytes: size, totalBytes: .known(size)), of: progress, publication: .final)
        return .installed(
            DownloadReceipt(
                file: destination, byteCount: UInt64(source.byteCount),
                contentType: answer.response.headers.value(of: "Content-Type"), serverDate: Self.serverDate(of: answer.response)))
    }

    /// Whether a 2xx answer completed the file: any whole-body answer does; a 206 does when it continued the
    /// partial file to the representation's end and the file now holds exactly that many bytes.
    private static func completes(_ response: TransportResponse, start: ResumePoint, size: Int) -> Bool {
        guard response.status == 206 else {
            return true
        }
        guard case .continuing(let offset, _) = start,
            let range = response.headers.value(of: "Content-Range").flatMap(ContentRange.init(header:)),
            range.continuesToEnd(from: offset)
        else {
            return false
        }
        return Int64(size) == range.last + 1
    }

    /// The text that identifies a download's resource in a continuation record: path and query.
    private static func resourceText(of request: DownloadRequest) -> String {
        let query = request.download.query.map(\.encoded).joined(separator: "&")
        return request.download.path.encoded + (query.isEmpty ? "" : "?" + query)
    }

    /// Moves the finished `temporary` file onto `destination` with rename(2) semantics: an existing
    /// destination is swapped out in one step, so a crash or failure never leaves the destination missing.
    /// `replaceItemAt` also installs the file when nothing is at `destination` yet; on failure the caller
    /// discards the partial download.
    private static func install(_ temporary: URL, at destination: URL) throws(NetworkFailure) {
        do {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: temporary)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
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

/// What one download exchange achieved.
private enum DownloadAttemptResult {
    /// The file is complete and installed.
    case installed(DownloadReceipt)
    /// The answer cannot complete the partial file; only a whole-body request can.
    case restartWholeBody
}
