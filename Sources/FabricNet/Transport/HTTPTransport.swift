package import FabricAPI
package import FabricCore
package import Foundation

/// The wire under the coordinator: starts one HTTP exchange and reports what happens to it.
///
/// Production uses `URLSessionTransport` (the two sessions of ES 1.3.3); unit tests drive a scripted one, so
/// admission, deadlines, epochs and classification run against a fake wire and a test clock. The transport
/// decides nothing: it reports the head, every chunk of bytes in both directions, and one completion; the
/// coordinator times, cancels and classifies.
package protocol HTTPTransport: Sendable {
    /// Starts `request` and reports to `observer` until exactly one completion. The handle cancels it.
    func start(_ request: TransportRequest, observer: any TransportObserver) -> any TransportHandle
    /// Closes idle connections so the next requests open new ones (after a network epoch, ES 1.3.7).
    func flushConnections() async
}

/// Receives the events of one exchange, from any thread.
package protocol TransportObserver: AnyObject, Sendable {
    /// The response head arrived (the first response byte).
    func transportReceivedHead()
    /// `byteCount` more response body bytes arrived.
    func transportReceived(byteCount: Int)
    /// The request body has sent `totalBytes` so far (uploads).
    func transportSent(totalBytes: Int64)
    /// The exchange ended; called exactly once.
    func transportFinished(_ completion: TransportCompletion)
    /// Whether Fabric has decided to cancel the exchange (a deadline, a bound, its last caller leaving): a transport
    /// that delivers a body before it has returned the exchange's handle stops delivering once this is true, as a
    /// cancelled URL-loading task stops. URL loading itself never delivers that early and does not read it.
    var cancelling: Bool { get }
}

/// An observer that never cancels on its own.
extension TransportObserver {
    /// Never.
    package var cancelling: Bool { false }
}

/// Cancels a started exchange; the transport then completes it with `.cancelled`.
package protocol TransportHandle: Sendable {
    /// Cancels the exchange; harmless after completion.
    func cancel()
    /// The request body bytes the transport has written to its connection so far, by its own count, which is current
    /// whenever it is read (URL loading's `countOfBytesSent`), unlike its progress reports, which reach the observer
    /// later on the transport's own queue; nil when the transport keeps no such count.
    var bodyBytesWritten: Int64? { get }
}

extension TransportHandle {
    /// A transport that keeps no count of its own: its progress reports are all there is.
    package var bodyBytesWritten: Int64? {
        nil
    }
}

/// How an exchange ended, as the transport reports it.
package enum TransportCompletion: Sendable {
    /// The server answered.
    case response(TransportResponse)
    /// URL loading failed.
    case failed(TransportErrorCode, RequestStart)
    /// The handle cancelled it; `start` says whether the request had left.
    case cancelled(RequestStart)
}

/// One request as the transport sends it.
package struct TransportRequest: Sendable {
    /// The HTTP method.
    package let method: HTTPMethod
    /// The absolute URL; never carries a token (lint L14).
    package let url: URL
    /// The headers other than `Authorization`.
    package let headers: [RequestHeader]
    /// The credential, inserted by `AuthorizationHeader.apply` only.
    package let authorization: RequestAuthorization
    /// The body.
    package let body: TransportBody
    /// Which session carries it (ES 1.3.3).
    package let session: SessionKind
    /// `URLRequest.timeoutInterval`: a backstop behind the coordinator's own first-byte and idle deadlines, or none
    /// when the coordinator's clock is a manual one, whose deadlines the real time of a backstop must not overtake.
    package let backstop: TransportBackstop
    /// Where the response body goes.
    package let destination: BodyDestination

    /// A request.
    package init(
        method: HTTPMethod, url: URL, headers: [RequestHeader], authorization: RequestAuthorization,
        body: TransportBody, session: SessionKind, backstop: TransportBackstop, destination: BodyDestination
    ) {
        self.method = method
        self.url = url
        self.headers = headers
        self.authorization = authorization
        self.body = body
        self.session = session
        self.backstop = backstop
        self.destination = destination
    }
}

/// The real-time limit a transport puts on one request behind the coordinator's own deadlines (ES 1.3.3).
///
/// The coordinator times every request on its injected clock; the transport's own limit only catches a watch that could
/// not run. On the system clock that limit is real time well behind the deadlines. On a manual clock the deadlines move
/// only when a test advances it, so a real-time limit would end requests the test still holds: there is none.
package enum TransportBackstop: Sendable, Hashable {
    /// `URLRequest.timeoutInterval` of this duration.
    case after(Duration)
    /// No per-request limit; only the session's resource limit applies.
    case none
}

/// One request header.
package struct RequestHeader: Sendable, Hashable {
    /// The name.
    package let name: String
    /// The value.
    package let value: String

    /// A header.
    package init(name: String, value: String) {
        self.name = name
        self.value = value
    }
}

/// The credential a request carries.
package enum RequestAuthorization: Sendable, Equatable {
    /// `Authorization: Bearer <token>`.
    case bearer(AccessToken)
    /// `Authorization: Bearer <identity token>`: an identity server's own token, sent only to that identity server
    /// (ES 1.2.8).
    case identityBearer(IdentityAccessToken)
    /// No credential.
    case none
}

/// A request body.
package enum TransportBody: Sendable, Hashable {
    /// No body.
    case none
    /// Bytes encoded once (JSON or form), so a resend carries identical bytes.
    case bytes([UInt8])
    /// A staged file streamed with its `Content-Length` (uploads).
    case file(StagedFile)
}

/// The two sessions of a process (ES 1.3.3).
package enum SessionKind: Sendable, Hashable {
    /// Sync, sends, pagination, fetches, keys, maintenance, authentication.
    case api
    /// Media downloads and uploads, so a 2 GB transfer never shares a connection with `/sync`.
    case transfer
}

extension RateClass {
    /// The session carrying this class, shared by routing and connection budgeting.
    var session: SessionKind {
        switch self {
        case .mediaDownload, .mediaUpload: .transfer
        case .sync, .send, .pagination, .fetch, .keys, .maintenance, .authentication: .api
        }
    }
}

/// Where a response body is collected.
package enum BodyDestination: Sendable, Hashable {
    /// In memory.
    case memory
    /// In memory up to `threshold` bytes, then in `partial`, renamed to `complete` when the body ends
    /// (`staging/spill/`, backbone 2.1).
    case spill(SpillPlan)
    /// A 2xx body is written to the plan's file (downloads); other bodies stay in memory for classification.
    case file(FileBodyPlan)
}

/// How a download's body is written to its file, so an interrupted download can continue (ES 1.3.8, Law 13).
///
/// The bytes written stay in the file when the exchange fails or is cancelled: the coordinator, which reads
/// the head the collector recorded, decides whether they are worth keeping. A `206` continues the file only
/// when its `Content-Range` starts exactly where the file ends; any other `206` is not written at all, so a
/// server that answers another range can never splice wrong bytes into the file. Any other 2xx replaces
/// the file's content from its first byte.
package struct FileBodyPlan: Sendable, Hashable {
    /// The file the body is written to.
    package let url: URL
    /// Which body the request asked for.
    package let start: BodyStart
    /// Receives the response head, so its validators are known even when the body fails.
    package let head: ResponseHeadRecord

    /// A plan writing to `url` for a request that asked for `start`, recording the head in `head`.
    package init(url: URL, start: BodyStart, head: ResponseHeadRecord) {
        self.url = url
        self.start = start
        self.head = head
    }
}

/// Which part of the representation a download request asked for.
package enum BodyStart: Sendable, Hashable {
    /// The whole body, written from the file's first byte.
    case wholeBody
    /// The bytes from this offset on (`Range: bytes=<offset>-`), appended to the first `offset` bytes of the
    /// file.
    case continuing(fromOffset: Int64)
}

/// Where a large body spills: a file of the account's `staging/spill/` folder (backbone 2.1), which the collector
/// creates through `AccountFolder` when it is missing, so a body that arrives after the logout journal's wipe retired
/// the account directory fails instead of bringing it back (backbone 3.1, EI 1.11).
package struct SpillPlan: Sendable, Hashable {
    /// The size above which the body moves to the file; a body whose head declares a larger length goes to the
    /// file from its first byte.
    package let threshold: Int
    /// The folder of both files.
    package let folder: AccountFolder
    /// The spill file's name.
    package let name: SpillFileName

    /// A plan spilling to `name` in `folder`.
    package init(threshold: Int, folder: AccountFolder, name: SpillFileName) {
        self.threshold = threshold
        self.folder = folder
        self.name = name
    }

    /// The file written while the body arrives.
    package var partial: URL { folder.url.appending(path: name.partialFileName, directoryHint: .notDirectory) }
    /// The name the finished file gets.
    package var complete: URL { folder.url.appending(path: name.fileName, directoryHint: .notDirectory) }
}
