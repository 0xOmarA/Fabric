import FabricAPI
import FabricCore
import FabricJSON
import Foundation
internal import Synchronization

/// Collects one URLSession task's response and reports it to the exchange's observer.
///
/// The body goes to memory, to a spill file once it passes the plan's threshold (backbone 2.1), or, for a
/// 2xx download, straight to the caller's file, so memory stays O(chunk) for large bodies (MEM-05). A body whose
/// head declares a length above the threshold spills from its first byte; any other body is held as `HeldBody`
/// describes, so passing the threshold neither grows a buffer by doubling nor copies it before the write. Error
/// bodies of downloads stay in memory because the classifier reads them. A download file keeps the bytes it
/// received when the exchange fails, so the coordinator can continue it with a range request (`FileBodyPlan`).
final class ResponseCollector: Sendable {
    /// The exchange being reported to.
    private let observer: any TransportObserver
    /// Where the body goes.
    private let destination: BodyDestination
    /// The collected state.
    private let state = Mutex(CollectorState())
    /// The body bytes held in memory now and at most (`net.responseBody`, backbone 6.4): a spilled or downloaded body
    /// stays at most one threshold, whatever its size.
    private let heldBytes: HeldBytes
    /// The body files open now (`files.open`, backbone 6.4): a spill or download file this collector opened and has not
    /// closed.
    private let openFiles: LiveCounter

    /// A collector reporting to `observer`, counting in `meters` (its transport's, taken from the census once).
    init(observer: any TransportObserver, destination: BodyDestination, meters: CollectorMeters = CollectorMeters(in: .standalone())) {
        self.observer = observer
        self.destination = destination
        heldBytes = meters.heldBytes
        openFiles = meters.openFiles
    }

    /// Runs `change` on the state and moves the census with what it did to the held bytes and the open file. A
    /// delivery of `arriving` bytes is held for the length of the change on top of what the state held, since the body
    /// held so far and the delivery are both in memory while the delivery is appended or written (a spill writes the
    /// held body and the delivery that passed the threshold together).
    private func changeState<Value>(arriving: Int = 0, _ change: (inout CollectorState) -> Value) -> Value {
        state.withLock { state in
            let before = CollectorHolding(state)
            heldBytes.hold(arriving)
            let value = change(&state)
            let after = CollectorHolding(state)
            let start = before.bytes &+ arriving
            if after.bytes > start {
                heldBytes.hold(after.bytes &- start)
            } else if after.bytes < start {
                heldBytes.release(start &- after.bytes)
            }
            switch (before.file, after.file) {
            case (false, true): openFiles.opened()
            case (true, false): openFiles.closed()
            case (false, false), (true, true): break
            }
            return value
        }
    }

    /// The response head arrived: it decides where the body goes, and how memory holds it when it goes there.
    func received(head response: HTTPURLResponse) {
        let fields = response.allHeaderFields.compactMap { key, value -> ResponseHeaders.Field? in
            guard let name = key as? String, let text = value as? String else {
                return nil
            }
            return ResponseHeaders.Field(name: name, value: text)
        }
        let head = ResponseHead(status: response.statusCode, headers: ResponseHeaders(fields: fields))
        let declared = DeclaredLength(head: head)
        let sink: BodySink =
            switch destination {
            case .memory: .memory
            case .spill(let plan): declared.exceeds(plan.threshold) ? Self.openSpillFile(plan) : .memory
            case .file(let plan): Self.fileSink(for: head, plan: plan)
            }
        let held = HeldBody(declared: declared, limit: SpillThreshold.standard.bytes)
        changeState { state in
            state.head = head
            state.sink = sink
            state.held = held
        }
        observer.transportReceivedHead()
    }

    /// Body bytes arrived, as one delivery of one or more contiguous regions. Each region is kept or written as it
    /// is, so a discontiguous delivery (URLSession's `NSData` over its network buffers) is never joined into one
    /// block first; a `Data` is one region.
    func received<Delivery: DataProtocol>(data delivery: Delivery) where Delivery.Regions.Element == Data {
        changeState(arriving: delivery.count) { state in
            for region in delivery.regions {
                Self.append(region, to: &state, destination: destination)
            }
        }
        observer.transportReceived(byteCount: delivery.count)
    }

    /// The size of each separate buffer the body is held in now, in body order (empty once it spilled, went to its file
    /// or finished): the census meters how many bytes are held, this tells how. A delivery's regions held as one buffer
    /// each, never joined into a block of the delivery's size, is what keeps a large unlengthed body from leaving large
    /// blocks to the allocator (backbone 2.1, BB-A22); `ResponseCollectorHoldingTests` reads it.
    var heldBufferSizes: [Int] {
        state.withLock { $0.held.bufferSizes }
    }

    /// Request body bytes went out.
    func sent(totalBytes: Int64) {
        observer.transportSent(totalBytes: totalBytes)
    }

    /// A redirect left the request's origin and its `Authorization` was removed (ES 1.3.3): the answer reports it,
    /// and every later hop goes without the token too.
    func withheldCredentials() {
        state.withLock { $0.credentials = .withheldOnRedirect }
    }

    /// Whether a redirect of this exchange has withheld `Authorization` so far.
    var credentials: CredentialDelivery {
        state.withLock { $0.credentials }
    }

    /// The metrics showed whether the request started (E10).
    func recorded(start: RequestStart) {
        state.withLock { $0.start = start }
    }

    /// The task ended with `error`, or successfully when it is `nil`.
    func finished(error: (any Error)?) {
        let completion = changeState { state in Self.completion(of: &state, error: error, destination: destination) }
        observer.transportFinished(completion)
    }

    /// The completion a finished task reports.
    private static func completion(of state: inout CollectorState, error: (any Error)?, destination: BodyDestination)
        -> TransportCompletion
    {
        if let error {
            switch destination {
            case .file: close(state.sink)
            case .memory, .spill: closeAndRemove(state.sink)
            }
            state.sink = .memory
            state.held = .empty
            switch (error as? URLError)?.code {
            case .some(.cancelled):
                return .cancelled(state.start)
            case .some(let code):
                return .failed(TransportErrorCodes.code(of: code), state.start)
            case .none:
                return .failed(.notURLLoading, state.start)
            }
        }
        guard let head = state.head else {
            return .failed(.badServerResponse, state.start)
        }
        let held = state.held
        state.held = .empty
        let sink = state.sink
        state.sink = .memory
        switch finishBody(sink, held: held, destination: destination) {
        case .some(let body):
            return .response(TransportResponse(status: head.status, headers: head.headers, body: body, credentials: state.credentials))
        case .none:
            return .failed(.destinationUnwritable, .started)
        }
    }

    /// Appends `data` to the body, moving a memory body to its spill file when it passes the threshold. The held
    /// bytes are taken out of the state before they are written, so they are freed as soon as the write ends.
    private static func append(_ data: Data, to state: inout CollectorState, destination: BodyDestination) {
        switch state.sink {
        case .memory:
            state.held.append(data)
            guard case .spill(let plan) = destination, state.held.byteCount > plan.threshold else {
                return
            }
            let held = state.held
            state.held = .empty
            state.sink = spill(held, to: openSpillFile(plan))
        case .file, .unwritable:
            state.sink = write(data, to: state.sink)
        case .discarding:
            break
        }
    }

    /// Writes `data` to a file sink; a failed write closes the file and makes the sink unwritable.
    private static func write(_ data: Data, to sink: BodySink) -> BodySink {
        switch sink {
        case .file(let handle, let url):
            do {
                try handle.write(contentsOf: data)
                return .file(handle, url)
            } catch {
                try? handle.close()
                return .unwritable
            }
        case .memory, .unwritable, .discarding:
            return sink
        }
    }

    /// Writes the bytes held in memory to a newly opened spill file, chunk by chunk; a failed write closes the file
    /// and makes the sink unwritable.
    private static func spill(_ held: consuming HeldBody, to sink: BodySink) -> BodySink {
        switch sink {
        case .file(let handle, let url):
            do {
                try held.write(to: handle)
                return .file(handle, url)
            } catch {
                try? handle.close()
                return .unwritable
            }
        case .memory, .unwritable, .discarding:
            return sink
        }
    }

    /// The finished body, or `nil` when its file failed. A spill file is renamed to its complete name.
    private static func finishBody(_ sink: BodySink, held: consuming HeldBody, destination: BodyDestination) -> JSONBody? {
        switch sink {
        case .memory:
            return .memory(held.joined())
        case .file(let handle, let url):
            do {
                try handle.close()
                let finished: URL
                switch destination {
                case .spill(let plan):
                    try? FileManager.default.removeItem(at: plan.complete)
                    try FileManager.default.moveItem(at: url, to: plan.complete)
                    finished = plan.complete
                case .memory, .file:
                    finished = url
                }
                return .source(try FileByteSource(url: finished))
            } catch {
                return nil
            }
        case .unwritable:
            return nil
        case .discarding:
            return .memory([])
        }
    }

    /// Where a download's body goes once its head arrived: the file from its first byte for a 2xx other than
    /// 206, the file after its first `offset` bytes for a 206 that continues exactly there, nowhere for any
    /// other 206 (the coordinator restarts the download), and memory for an error body. The head is recorded
    /// for the coordinator first.
    private static func fileSink(for head: ResponseHead, plan: FileBodyPlan) -> BodySink {
        plan.head.record(head)
        guard (200..<300).contains(head.status) else {
            return .memory
        }
        guard head.status == 206 else {
            return openFile(plan.url)
        }
        guard case .continuing(let offset) = plan.start,
            let range = head.headers.value(of: "Content-Range").flatMap(ContentRange.init(header:)),
            range.first == offset
        else {
            return .discarding
        }
        return openFile(plan.url, keepingFirst: offset)
    }

    /// Opens a body file for appending after its first `offset` bytes, cutting anything beyond them; a file
    /// shorter than `offset` cannot be continued and is not written.
    private static func openFile(_ url: URL, keepingFirst offset: Int64) -> BodySink {
        do {
            let handle = try FileHandle(forUpdating: url)
            guard try handle.seekToEnd() >= UInt64(clamping: offset) else {
                try? handle.close()
                return .discarding
            }
            try handle.truncate(atOffset: UInt64(clamping: offset))
            try handle.seek(toOffset: UInt64(clamping: offset))
            return .file(handle, url)
        } catch {
            return .unwritable
        }
    }

    /// Opens (truncating) a spill plan's partial file, creating its folder through `AccountFolder` when missing: a body
    /// that arrives after the logout journal's wipe retired the account directory is unwritable and never brings the
    /// directory back (backbone 3.1, EI 1.11).
    private static func openSpillFile(_ plan: SpillPlan) -> BodySink {
        do throws(AccountFolderFailure) {
            try plan.folder.create(.standard)
        } catch {
            return .unwritable
        }
        return openFile(plan.partial)
    }

    /// Opens (truncating) a body file in a folder that exists: a download's caller made its folder (the media cache's,
    /// a temporary file's, an `AccountFolder`), and the collector creates none.
    private static func openFile(_ url: URL) -> BodySink {
        do {
            guard FileManager.default.createFile(atPath: url.path(percentEncoded: false), contents: nil) else {
                return .unwritable
            }
            return .file(try FileHandle(forWritingTo: url), url)
        } catch {
            return .unwritable
        }
    }

    /// Closes and deletes a partial body file after a failure.
    private static func closeAndRemove(_ sink: BodySink) {
        if case .file(let handle, let url) = sink {
            try? handle.close()
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Closes a partial download file after a failure, keeping its bytes for the coordinator to continue.
    private static func close(_ sink: BodySink) {
        if case .file(let handle, _) = sink {
            try? handle.close()
        }
    }
}

/// The mutable part of a collector.
private struct CollectorState {
    /// The response head, once it arrived.
    var head: ResponseHead?
    /// Where body bytes go now.
    var sink: BodySink = .memory
    /// The body bytes held in memory while the sink is `memory`.
    var held = HeldBody.empty
    /// Whether the request started, from the metrics.
    var start: RequestStart = .notStarted
    /// Whether a redirect removed `Authorization`.
    var credentials: CredentialDelivery = .asSent
}

/// The census meters every response collector of one transport moves (backbone 6.4): the body bytes held in memory
/// (`net.responseBody`) and the body files open (`files.open`). A transport takes them from its census once, when it is
/// built, so a composition root's census lists both at zero before its first request runs, and every collector it
/// makes counts in the same two meters.
struct CollectorMeters: Sendable {
    /// The body bytes held in memory now and at most.
    let heldBytes: HeldBytes
    /// The spill and download files open now.
    let openFiles: LiveCounter

    /// The two meters of `census`, made there now when no site made them yet.
    init(in census: ResourceCensus) {
        heldBytes = census.heldBytes(CensusName("net.responseBody"))
        openFiles = census.counter(CensusName("files.open"))
    }
}

/// What a collector's state holds, as the census counts it.
private struct CollectorHolding {
    /// The body bytes held in memory.
    let bytes: Int
    /// Whether a body file is open.
    let file: Bool

    /// What `state` holds.
    init(_ state: CollectorState) {
        bytes = state.held.byteCount
        switch state.sink {
        case .file: file = true
        case .memory, .unwritable, .discarding: file = false
        }
    }
}

/// Where body bytes are written.
private enum BodySink {
    /// The collector's memory buffer.
    case memory
    /// An open file.
    case file(FileHandle, URL)
    /// The file failed; later bytes are dropped and the exchange fails as a local fault.
    case unwritable
    /// A 206 that does not continue the file: its bytes are dropped and the body reads as empty.
    case discarding
}

/// URL-loading error codes as the classifier names them.
enum TransportErrorCodes {
    /// The classifier's code for a URL-loading code.
    static func code(of code: URLError.Code) -> TransportErrorCode {
        switch code {
        case .notConnectedToInternet: .notConnectedToInternet
        case .dataNotAllowed: .dataNotAllowed
        case .internationalRoamingOff: .internationalRoamingOff
        case .cannotFindHost: .cannotFindHost
        case .dnsLookupFailed: .dnsLookupFailed
        case .cannotConnectToHost: .cannotConnectToHost
        case .secureConnectionFailed: .tls(.handshake)
        case .serverCertificateHasBadDate, .serverCertificateNotYetValid: .tls(.certificateDate)
        case .serverCertificateUntrusted, .serverCertificateHasUnknownRoot: .tls(.certificateUntrusted)
        case .clientCertificateRejected, .clientCertificateRequired: .tls(.clientCertificateRequired)
        case .timedOut: .timedOut
        case .networkConnectionLost: .networkConnectionLost
        case .badServerResponse: .badServerResponse
        case .cannotParseResponse, .cannotDecodeRawData, .cannotDecodeContentData: .cannotParseResponse
        case .fileDoesNotExist, .noPermissionsToReadFile: .stagedFileUnreadable
        case .cannotCreateFile, .cannotOpenFile, .cannotWriteToFile: .destinationUnwritable
        default: .other(code: code.rawValue)
        }
    }
}
