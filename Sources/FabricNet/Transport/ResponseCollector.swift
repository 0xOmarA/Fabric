import FabricAPI
import FabricCore
import FabricJSON
import Foundation
internal import Synchronization

/// Collects one URLSession task's response and reports it to the exchange's observer.
///
/// The body goes to memory, to a spill file once it passes the plan's threshold (backbone 2.1), or, for a
/// 2xx download, straight to the caller's file, so memory stays O(chunk) for large bodies (MEM-05). Error
/// bodies of downloads stay in memory because the classifier reads them.
final class ResponseCollector: Sendable {
    /// The exchange being reported to.
    private let observer: any TransportObserver
    /// Where the body goes.
    private let destination: BodyDestination
    /// The collected state.
    private let state = Mutex(CollectorState())

    /// A collector reporting to `observer`.
    init(observer: any TransportObserver, destination: BodyDestination) {
        self.observer = observer
        self.destination = destination
    }

    /// The response head arrived.
    func received(head response: HTTPURLResponse) {
        let fields = response.allHeaderFields.compactMap { key, value -> ResponseHeaders.Field? in
            guard let name = key as? String, let text = value as? String else {
                return nil
            }
            return ResponseHeaders.Field(name: name, value: text)
        }
        let status = response.statusCode
        let sink: BodySink =
            switch destination {
            case .memory, .spill: .memory
            case .file(let url): (200..<300).contains(status) ? Self.openFile(url) : .memory
            }
        state.withLock { state in
            state.head = ResponseHead(status: status, headers: ResponseHeaders(fields: fields))
            state.sink = sink
        }
        observer.transportReceivedHead()
    }

    /// Body bytes arrived.
    func received(data: Data) {
        state.withLock { state in
            Self.append(data, to: &state, destination: destination)
        }
        observer.transportReceived(byteCount: data.count)
    }

    /// Request body bytes went out.
    func sent(totalBytes: Int64) {
        observer.transportSent(totalBytes: totalBytes)
    }

    /// The metrics showed whether the request started (E10).
    func recorded(start: RequestStart) {
        state.withLock { $0.start = start }
    }

    /// The task ended with `error`, or successfully when it is `nil`.
    func finished(error: (any Error)?) {
        let completion = state.withLock { state in Self.completion(of: &state, error: error, destination: destination) }
        observer.transportFinished(completion)
    }

    /// The completion a finished task reports.
    private static func completion(of state: inout CollectorState, error: (any Error)?, destination: BodyDestination)
        -> TransportCompletion
    {
        if let error {
            closeAndRemove(state.sink)
            state.sink = .memory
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
        switch finishBody(state.sink, memory: state.memory, destination: destination) {
        case .some(let body):
            return .response(TransportResponse(status: head.status, headers: head.headers, body: body))
        case .none:
            return .failed(.destinationUnwritable, .started)
        }
    }

    /// Appends `data` to the body, moving a memory body to its spill file when it passes the threshold.
    private static func append(_ data: Data, to state: inout CollectorState, destination: BodyDestination) {
        switch state.sink {
        case .memory:
            state.memory.append(contentsOf: data)
            guard case .spill(let plan) = destination, state.memory.count > plan.threshold else {
                return
            }
            let opened = openFile(plan.partial)
            state.sink = write(Data(state.memory), to: opened)
            state.memory = []
        case .file, .unwritable:
            state.sink = write(data, to: state.sink)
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
        case .memory, .unwritable:
            return sink
        }
    }

    /// The finished body, or `nil` when its file failed. A spill file is renamed to its complete name.
    private static func finishBody(_ sink: BodySink, memory: [UInt8], destination: BodyDestination) -> JSONBody? {
        switch sink {
        case .memory:
            return .memory(memory)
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
        }
    }

    /// Opens (truncating) a body file.
    private static func openFile(_ url: URL) -> BodySink {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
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
}

/// The mutable part of a collector.
private struct CollectorState {
    /// The response head, once it arrived.
    var head: ResponseHead?
    /// Where body bytes go now.
    var sink: BodySink = .memory
    /// The body bytes held in memory.
    var memory: [UInt8] = []
    /// Whether the request started, from the metrics.
    var start: RequestStart = .notStarted
}

/// Status and headers.
private struct ResponseHead {
    /// The status.
    let status: Int
    /// The headers.
    let headers: ResponseHeaders
}

/// Where body bytes are written.
private enum BodySink {
    /// The collector's memory buffer.
    case memory
    /// An open file.
    case file(FileHandle, URL)
    /// The file failed; later bytes are dropped and the exchange fails as a local fault.
    case unwritable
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
