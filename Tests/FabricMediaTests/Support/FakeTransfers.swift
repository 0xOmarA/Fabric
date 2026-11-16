import FabricAPI
import FabricCore
import FabricMedia
import Foundation
import Synchronization

/// A `TransferSender` that answers downloads from a script, so the media repository's state machine can be
/// driven without a server: bytes written to the destination, a classified failure, or an answer held until
/// the download is cancelled. It is the repository's `DownloadMeter` too: a chunked answer publishes its written bytes
/// after each chunk, as the coordinator's board does, and stops writing once the watcher's bound is passed.
final class FakeTransfers: TransferSender, DownloadMeter, Sendable {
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

    /// The downloads cancelled so far.
    var cancellations: Int {
        state.withLock { $0.cancellations }
    }

    /// The most bytes a chunked answer wrote, by request path.
    func written(_ path: String) -> Int {
        state.withLock { $0.written[path] ?? 0 }
    }

    /// Hands each count a chunked answer of `transfer` publishes to `passes` until it answers true; false once cancelled.
    func watch(_ transfer: TransferID, until passes: @escaping @Sendable (Int64) -> Bool) async -> Bool {
        let watch = CountWatch(passes: passes)
        state.withLock { $0.watches[transfer] = watch }
        defer { state.withLock { state in if state.watches[transfer] === watch { state.watches[transfer] = nil } } }
        return await withTaskCancellationHandler {
            await watch.wait()
        } onCancel: {
            watch.end(passed: false)
        }
    }

    /// Writes `data` in `chunk`-byte pieces to the partial file beside `destination`, publishing the count after each;
    /// true once a watcher's bound was passed (the bytes stop there), false when every byte was written.
    private func writeChunks(_ data: Data, chunk: Int, into destination: URL, path: String, transfer: TransferID) throws(NetworkFailure) -> Bool {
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
            let end = min(offset + chunk, data.count)
            do {
                try handle.write(contentsOf: data[offset..<end])
            } catch {
                throw .localFault(.unclassifiedTransportOutcome)
            }
            offset = end
            let watch = state.withLock { state -> CountWatch? in
                state.written[path] = max(state.written[path] ?? 0, offset)
                return state.watches[transfer]
            }
            if let watch, watch.passes(Int64(offset)) {
                watch.end(passed: true)
                return true
            }
        }
        try? handle.close()
        do {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
        } catch {
            throw .localFault(.unclassifiedTransportOutcome)
        }
        return false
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
            let woken = state.waiters.filter { $0.count <= state.requests.count }
            state.waiters.removeAll { $0.count <= state.requests.count }
            let pathOnly = request.download.path.encoded
            return (state.answers[path] ?? state.answers[pathOnly] ?? .failure(.rejected(.notFound, status: 404)), woken)
        }
        woken.forEach { $0.continuation.resume() }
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
            guard try writeChunks(data, chunk: chunk, into: target.destination, path: path, transfer: progress) else {
                return DownloadReceipt(
                    file: target.destination, byteCount: UInt64(data.count), contentType: nil, serverDate: .unknown(.notReportedByServer))
            }
            await holdUntilCancelled()
            throw .cancelled
        case .hold:
            await holdUntilCancelled()
            throw .cancelled
        }
    }

    /// Parks until the download is cancelled, then counts the cancellation.
    private func holdUntilCancelled() async {
        let hold = HeldDownload()
        await withTaskCancellationHandler {
            await hold.wait()
        } onCancel: {
            hold.cancel()
        }
        state.withLock { $0.cancellations += 1 }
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
    /// Whatever `gate` is opened with, written `chunk` bytes at a time to the partial file beside the destination with
    /// the count published after each (the coordinator's board), then moved into place; once the watcher's bound is
    /// passed no more bytes are written and the download is held until cancelled, which leaves the partial file.
    case chunked(FakeGate, chunk: Int)
}

/// One watcher of a transfer's counts: its bound and its parked wait.
private final class CountWatch: Sendable {
    /// Whether a count passes the watcher's bound.
    let passes: @Sendable (Int64) -> Bool
    /// The parked waiter, or how the watch ended before it parked.
    private let state = Mutex(CountWatchState.open)

    /// A watch of `passes`.
    init(passes: @escaping @Sendable (Int64) -> Bool) {
        self.passes = passes
    }

    /// Parks until `end(passed:)`; answers what it was ended with.
    func wait() async -> Bool {
        await TrackedContinuation.wait { (resumer: TrackedResumer<Bool, Never>) in
            let ended = state.withLock { state -> Bool? in
                guard case .ended(let passed) = state else {
                    state = .parked(resumer)
                    return nil
                }
                return passed
            }
            if let ended {
                resumer.resume(returning: ended)
            }
        }
    }

    /// Ends the watch; only the first end counts.
    func end(passed: Bool) {
        let parked = state.withLock { state -> TrackedResumer<Bool, Never>? in
            switch state {
            case .ended: return nil
            case .open:
                state = .ended(passed)
                return nil
            case .parked(let resumer):
                state = .ended(passed)
                return resumer
            }
        }
        parked?.resume(returning: passed)
    }
}

/// The state of a count watch.
private enum CountWatchState {
    /// Neither parked nor ended.
    case open
    /// Parked.
    case parked(TrackedResumer<Bool, Never>)
    /// Ended, passed or not.
    case ended(Bool)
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
    /// Downloads cancelled.
    var cancellations = 0
    /// The most bytes a chunked answer wrote, by path.
    var written: [String: Int] = [:]
    /// The watchers of counts, by transfer.
    var watches: [TransferID: CountWatch] = [:]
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
