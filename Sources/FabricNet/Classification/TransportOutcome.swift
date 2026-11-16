package import FabricAPI
package import FabricJSON

/// What one HTTP exchange produced, as the transport saw it: the input of `FailureClassifier` (ES 1.3.4).
///
/// Every classifier rule is a unit test over a recorded value of this type, so it carries only facts the
/// transport measures: the response, or the URL-loading error with whether the request ever left the
/// machine, or the reason Fabric itself stopped the exchange.
package enum TransportOutcome: Sendable {
    /// The server answered (any status).
    case response(TransportResponse)
    /// URL loading failed; `start` says whether the server can have seen the request (E10).
    case transportError(TransportErrorCode, RequestStart)
    /// Fabric cancelled the exchange itself.
    case cancelledByFabric(FabricCancellation)
}

/// A server answer: status, headers and the body, in memory or spilled to a file, and whether the server that gave
/// it saw the credential Fabric sent.
package struct TransportResponse: Sendable {
    /// The HTTP status code.
    package let status: Int
    /// The response headers.
    package let headers: ResponseHeaders
    /// The body bytes.
    package let body: JSONBody
    /// Whether a redirect withheld `Authorization` on the way to this answer, so the classifier never reads a
    /// refusal by a server that never saw the token as a verdict on the token (ES 1.3.3, 1.3.4).
    package let credentials: CredentialDelivery

    /// A response of `status` with `headers` and `body`; `credentials` is `.asSent` unless a redirect withheld
    /// `Authorization` before this answer.
    package init(status: Int, headers: ResponseHeaders, body: JSONBody, credentials: CredentialDelivery = .asSent) {
        self.status = status
        self.headers = headers
        self.body = body
        self.credentials = credentials
    }

    /// The response as FabricAPI's decoders take it.
    package var http: HTTPResponse {
        HTTPResponse(status: status, headers: headers, body: body)
    }
}

/// Whether the request that produced an answer carried the `Authorization` Fabric put on it (ES 1.3.3).
///
/// Authenticated media may be redirected (307/308) to a content delivery network; the transport removes the token
/// from every hop that leaves the homeserver's origin, and the answer then comes from a server that never saw it.
package enum CredentialDelivery: Sendable, Hashable {
    /// Every hop carried what Fabric set: the token, or nothing for a request sent without one.
    case asSent
    /// A redirect left the request's origin, so `Authorization` was removed from that hop and every later one.
    case withheldOnRedirect
}

/// Whether a request left the machine, read from URLSession's task metrics (`requestStartDate`, E10).
package enum RequestStart: Sendable, Hashable {
    /// No request start was recorded: the server cannot have seen the request, whatever its effect.
    case notStarted
    /// The request started; it may have been processed.
    case started
}

/// The URL-loading error codes the classifier distinguishes; everything else keeps its raw code.
package enum TransportErrorCode: Sendable, Hashable {
    /// `notConnectedToInternet`.
    case notConnectedToInternet
    /// `dataNotAllowed` (cellular data off).
    case dataNotAllowed
    /// `internationalRoamingOff`.
    case internationalRoamingOff
    /// `cannotFindHost`.
    case cannotFindHost
    /// `dnsLookupFailed`.
    case dnsLookupFailed
    /// `cannotConnectToHost` (refused).
    case cannotConnectToHost
    /// A TLS handshake or certificate failure.
    case tls(TLSFailure)
    /// `timedOut`, or a coordinator deadline that expired (first byte or idle, ES 1.2.1).
    case timedOut
    /// `networkConnectionLost`.
    case networkConnectionLost
    /// `badServerResponse`.
    case badServerResponse
    /// `cannotParseResponse`.
    case cannotParseResponse
    /// The staged file of an upload could not be read (`fileDoesNotExist`, `noPermissionsToReadFile`).
    case stagedFileUnreadable
    /// A download or spill file could not be written (`cannotCreateFile`, `cannotWriteToFile`, a full disk).
    case destinationUnwritable
    /// Any other URL-loading code, kept for the log.
    case other(code: Int)
    /// The task failed with an error that is not a `URLError`, so it carries no URL-loading code at all.
    case notURLLoading
    /// Fabric cancelled the exchange because its body passed this many bytes, its bound (`ResponseBounds`).
    case responseTooLarge(limit: Int)
}

/// Why Fabric cancelled an exchange (ES 1.3.4 "the task was cancelled by Fabric").
package enum FabricCancellation: Sendable, Hashable {
    /// Every caller waiting on it was cancelled.
    case caller
    /// A network epoch cancelled it before its first response byte or after its bytes stopped (ES 1.3.7).
    case networkEpoch
    /// An ownership yield cancelled the `/sync` request before its first response byte (backbone 3.3).
    case yield
}
