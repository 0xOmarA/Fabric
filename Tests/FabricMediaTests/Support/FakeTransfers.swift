import FabricAPI
import FabricCore
import Foundation
import Synchronization

/// A `TransferSender` that answers downloads from a script, so the media repository's state machine can be
/// driven without a server: bytes written to the destination, a classified failure, or an answer held until
/// the download is cancelled.
final class FakeTransfers: TransferSender, Sendable {
    /// Scripts, requests and waiters.
    private let state = Mutex(FakeTransfersState())

    /// An empty script: every download fails with a 404.
    init() {}

    /// Answers every download of `path` (the encoded request path) with `answer`.
    func answer(_ path: String, with answer: FakeAnswer) {
        state.withLock { $0.answers[path] = answer }
    }

    /// The request paths seen so far, query included, in order.
    var requests: [String] {
        state.withLock { $0.requests }
    }

    /// How many automatic downloads the reader opened.
    var openings: Int { state.withLock { $0.openings } }

    /// The download limit of each request, in order.
    var limits: [DownloadLimit] {
        state.withLock { $0.limits }
    }

    /// The downloads cancelled so far.
    var cancellations: Int {
        state.withLock { $0.cancellations }
    }

    /// The most bytes a chunked answer wrote, by request path.
    func written(_ path: String) -> Int {
        state.withLock { $0.written[path] ?? 0 }
    }

    /// The answer limit each download carried, in order.
    var answerLimits: [AnswerLimit] {
        state.withLock { $0.answerLimits }
    }

    /// Writes `data` in `chunk`-byte pieces to the partial file beside `destination`, then moves it into place; cut one
    /// byte past `limit` as the coordinator cuts an answer (the partial file deleted, `tooLarge`).
    private func writeChunks(_ data: Data, chunk: Int, into destination: URL, path: String, limit: AnswerLimit) throws(NetworkFailure) {
        let partial = destination.deletingLastPathComponent()
            .appending(path: ".\(destination.lastPathComponent).download", directoryHint: .notDirectory)
        guard FileManager.default.createFile(atPath: partial.path(percentEncoded: false), contents: nil),
            let handle = try? FileHandle(forWritingTo: partial)
        else {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        defer { try? handle.close() }
        var offset = 0
        while offset < data.count {
            var end = min(offset + chunk, data.count)
            if case .atMost(let most) = limit {
                end = min(end, most + 1)
            }
            do {
                try handle.write(contentsOf: data[offset..<end])
            } catch {
                throw .localFault(.unclassifiedTransportOutcome)
            }
            offset = end
            state.withLock { $0.written[path] = max($0.written[path] ?? 0, offset) }
            if case .atMost(let most) = limit, offset > most {
                try? FileManager.default.removeItem(at: partial)
                throw .protocolViolation(.tooLarge(limit: most))
            }
        }
        try? handle.close()
        do {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
    }

    /// Returns once at least `count` downloads arrived.
    func waitForRequests(_ count: Int) async {
        await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
            let ready = state.withLock { state -> Bool in
                guard state.requests.count < count else {
                    return true
                }
                state.waiters.append(RequestWaiter(count: count, continuation: continuation))
                return false
            }
            if ready {
                continuation.resume()
            }
        }
    }

    /// Uploads are not part of these tests.
    func upload(_ request: UploadRequest, progress: TransferID) async throws(NetworkFailure) -> UploadReceipt {
        throw .localFault(.unclassifiedTransportOutcome)
    }

    /// Answers a download from the script.
    func download(_ request: DownloadRequest, into target: DownloadTarget, progress: TransferID) async throws(NetworkFailure)
        -> DownloadReceipt
    {
        let query = request.download.query.map(\.encoded).joined(separator: "&")
        let path = request.download.path.encoded + (query.isEmpty ? "" : "?" + query)
        let (answer, woken) = state.withLock { state -> (FakeAnswer, [RequestWaiter]) in
            state.requests.append(path)
            state.limits.append(request.limit)
            state.answerLimits.append(request.options.answerLimit)
            let woken = state.waiters.filter { $0.count <= state.requests.count }
            state.waiters.removeAll { $0.count <= state.requests.count }
            let pathOnly = request.download.path.encoded
            return (state.answers[path] ?? state.answers[pathOnly] ?? .failure(.rejected(.notFound, status: 404)), woken)
        }
        woken.forEach { $0.continuation.resume() }
        request.opening?.whenOpened { [weak self] in self?.state.withLock { $0.openings += 1 } }
        var resolved = answer
        if case .gated(let gate) = answer {
            resolved = .bytes(await gate.bytes())
        }
        switch resolved {
        case .gated:
            throw .localFault(.unclassifiedTransportOutcome)
        case .resuming(let gate):
            let rest = await gate.bytes()
            let partial = target.destination.deletingLastPathComponent()
                .appending(path: ".\(target.destination.lastPathComponent).download", directoryHint: .notDirectory)
            do {
                let handle = try FileHandle(forWritingTo: partial)
                try handle.seekToEnd()
                try handle.write(contentsOf: rest)
                try handle.close()
                try FileManager.default.moveItem(at: partial, to: target.destination)
            } catch {
                throw .localFault(.unclassifiedTransportOutcome)
            }
            let size = (try? FileManager.default.attributesOfItem(atPath: target.destination.path(percentEncoded: false))[.size] as? NSNumber)?
                .uint64Value ?? 0
            return DownloadReceipt(file: target.destination, byteCount: size, contentType: nil, serverDate: .unknown(.notReportedByServer))
        case .installedThenHeld(let data, let gate):
            do {
                try data.write(to: target.destination, options: .atomic)
            } catch {
                throw .localFault(.unclassifiedTransportOutcome)
            }
            _ = await gate.bytes()
            return DownloadReceipt(
                file: target.destination, byteCount: UInt64(data.count), contentType: nil, serverDate: .unknown(.notReportedByServer))
        case .bytes(let data):
            do {
                try data.write(to: target.destination, options: .atomic)
            } catch {
                throw .localFault(.unclassifiedTransportOutcome)
            }
            return DownloadReceipt(
                file: target.destination, byteCount: UInt64(data.count), contentType: nil, serverDate: .unknown(.notReportedByServer))
        case .failure(let failure):
            throw failure
        case .chunked(let gate, let chunk):
            let data = await gate.bytes()
            try writeChunks(data, chunk: chunk, into: target.destination, path: path, limit: request.options.answerLimit)
            return DownloadReceipt(
                file: target.destination, byteCount: UInt64(data.count), contentType: nil, serverDate: .unknown(.notReportedByServer))
        case .hold:
            let hold = HeldDownload()
            await withTaskCancellationHandler {
                await hold.wait()
            } onCancel: {
                hold.cancel()
            }
            state.withLock { $0.cancellations += 1 }
            throw .cancelled
        }
    }
}

/// How a scripted download answers.
enum FakeAnswer: Sendable {
    /// These bytes.
    case bytes(Data)
    /// This failure.
    case failure(NetworkFailure)
    /// Nothing until the download is cancelled.
    case hold
    /// Whatever `gate` is opened with, once it is.
    case gated(FakeGate)
    /// A download continuing the partial file already beside its destination (`.<name>.download`): once `gate` opens,
    /// its bytes are appended to that file, which then moves into place, as the coordinator installs a download. A
    /// partial file deleted meanwhile fails the download, as the rename of a real one would.
    case resuming(FakeGate)
    /// These bytes installed at the destination at once, then the answer held until `gate` opens: the moment between a
    /// download's file reaching its final name and the repository indexing it (the hash check of an attachment).
    case installedThenHeld(Data, FakeGate)
    /// Whatever `gate` is opened with, written `chunk` bytes at a time to the partial file beside the destination, then
    /// moved into place; the download's answer limit (`SendOptions.answerLimit`) cuts it one byte past, as the
    /// coordinator does, deleting the partial file and failing as `tooLarge`.
    case chunked(FakeGate, chunk: Int)
}

/// An answer the test opens when it chooses: each download waiting on it gets the bytes then.
final class FakeGate: Sendable {
    /// The bytes once opened, and the downloads parked until then.
    private let state = Mutex(FakeGateState())

    /// A closed gate.
    init() {}

    /// Opens the gate with `data`.
    func open(with data: Data) {
        let waiting = state.withLock { state -> [TrackedResumer<Data, Never>] in
            state.data = data
            defer { state.waiting.removeAll() }
            return state.waiting
        }
        waiting.forEach { $0.resume(returning: data) }
    }

    /// The bytes, once the gate opens.
    func bytes() async -> Data {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Data, Never>) in
            let open = state.withLock { state -> Data? in
                guard let data = state.data else {
                    state.waiting.append(resumer)
                    return nil
                }
                return data
            }
            if let open {
                resumer.resume(returning: open)
            }
        }
    }
}

/// The state of a gate.
private struct FakeGateState {
    /// The bytes it opened with.
    var data: Data?
    /// The downloads waiting.
    var waiting: [TrackedResumer<Data, Never>] = []
}

/// The state of a fake.
private struct FakeTransfersState {
    /// Answers by path.
    var answers: [String: FakeAnswer] = [:]
    /// Requests seen.
    var requests: [String] = []
    var openings = 0
    /// The limit of each request seen.
    var limits: [DownloadLimit] = []
    /// The answer limit each download carried.
    var answerLimits: [AnswerLimit] = []
    /// The most bytes a chunked answer wrote, by path.
    var written: [String: Int] = [:]
    /// Downloads cancelled.
    var cancellations = 0
    /// Waiters for a request count.
    var waiters: [RequestWaiter] = []
}

/// One download held until its task is cancelled: a tracked wait (backbone 3.7), so a held download leaves the
/// repository's activity quiescent and its cancellation counts it busy again until the fetch has reported back.
private final class HeldDownload: Sendable {
    /// The parked waiter, or whether cancellation came first.
    private let state = Mutex(HoldState.open)

    /// Parks until `cancel()`.
    func wait() async {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Void, Never>) in
            let cancelled = state.withLock { state -> Bool in
                guard case .open = state else {
                    return true
                }
                state = .parked(resumer)
                return false
            }
            if cancelled {
                resumer.resume(returning: ())
            }
        }
    }

    /// Ends the wait.
    func cancel() {
        let parked = state.withLock { state -> TrackedResumer<Void, Never>? in
            defer { state = .cancelled }
            guard case .parked(let resumer) = state else {
                return nil
            }
            return resumer
        }
        parked?.resume(returning: ())
    }
}

/// The state of a held download.
private enum HoldState {
    /// Neither parked nor cancelled.
    case open
    /// Parked.
    case parked(TrackedResumer<Void, Never>)
    /// Cancelled.
    case cancelled
}

/// A waiter for a request count.
private struct RequestWaiter {
    /// The count it waits for.
    let count: Int
    /// Resumed when reached.
    let continuation: CheckedContinuation<Void, Never>
}
