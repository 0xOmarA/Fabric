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
}

/// Cancels a started exchange; the transport then completes it with `.cancelled`.
package protocol TransportHandle: Sendable {
    /// Cancels the exchange; harmless after completion.
    func cancel()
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
    /// `URLRequest.timeoutInterval`: a backstop behind the coordinator's own first-byte and idle deadlines.
    package let backstop: Duration
    /// Where the response body goes.
    package let destination: BodyDestination

    /// A request.
    package init(
        method: HTTPMethod, url: URL, headers: [RequestHeader], authorization: RequestAuthorization,
        body: TransportBody, session: SessionKind, backstop: Duration, destination: BodyDestination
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

/// Where a response body is collected.
package enum BodyDestination: Sendable, Hashable {
    /// In memory.
    case memory
    /// In memory up to `threshold` bytes, then in `partial`, renamed to `complete` when the body ends
    /// (`staging/spill/`, backbone 2.1).
    case spill(SpillPlan)
    /// A 2xx body is written to the file (downloads); other bodies stay in memory for classification.
    case file(URL)
}

/// Where a large body spills.
package struct SpillPlan: Sendable, Hashable {
    /// The size above which the body moves to the file.
    package let threshold: Int
    /// The file written while the body arrives.
    package let partial: URL
    /// The name the finished file gets.
    package let complete: URL

    /// A plan.
    package init(threshold: Int, partial: URL, complete: URL) {
        self.threshold = threshold
        self.partial = partial
        self.complete = complete
    }
}
