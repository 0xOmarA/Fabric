package import FabricAPI
package import FabricCore
package import FabricJSON

/// What the server does with a request: answer it, or fail it at the transport.
package enum ServerOutcome: Sendable, Equatable {
    /// An HTTP answer.
    case response(ServerResponse)
    /// No HTTP answer: the connection failed as `ServerFault` says.
    case fault(ServerFault)
}

/// An HTTP answer as a script or a route writes it. The server adds `Content-Type` from the body and `Date` from its
/// own clock when it delivers the answer, and applies the shaping rules of the request (`ResponseShaping`).
package struct ServerResponse: Sendable, Equatable {
    /// The HTTP status.
    package let status: Int
    /// Headers besides `Content-Type` and `Date` (`Retry-After`, `ETag`).
    package let headers: [ResponseHeaders.Field]
    /// The body.
    package let body: ServerResponseBody

    /// An answer.
    package init(status: Int, headers: [ResponseHeaders.Field] = [], body: ServerResponseBody) {
        self.status = status
        self.headers = headers
        self.body = body
    }

    /// A `200` with a JSON body.
    package static func ok(_ json: JSONValue) -> ServerResponse {
        ServerResponse(status: 200, body: .json(json))
    }

    /// A JSON answer with `status`.
    package static func json(status: Int, _ json: JSONValue) -> ServerResponse {
        ServerResponse(status: status, body: .json(json))
    }

    /// A Matrix error answer: `status` with `{"errcode": errcode, "error": message}`.
    package static func matrixError(status: Int, errcode: String, message: String) -> ServerResponse {
        ServerResponse(status: status, body: .json(["errcode": .string(errcode), "error": .string(message)]))
    }
}

/// A response body.
package enum ServerResponseBody: Sendable, Equatable {
    /// JSON, which shaping rules can rewrite; delivered as `application/json`.
    case json(JSONValue)
    /// Bytes delivered as they are, with their content type (media, an unparseable answer); never shaped.
    case bytes([UInt8], contentType: String)
}

/// How a connection fails instead of carrying an HTTP answer.
package enum ServerFault: Sendable, Hashable {
    /// The request never reached the server: no path, a refused connection.
    case notConnected
    /// The request reached the server and the connection dropped before the answer came back: a read lost its answer,
    /// a write has an unknown outcome.
    case connectionLost
    /// The request reached the server and no answer came back in time.
    case timedOut
}

/// What the caller of one request gets back.
package enum ServerReply: Sendable, Equatable {
    /// The server answered.
    case answered(DeliveredResponse)
    /// The connection failed.
    case failed(ServerFault)
    /// The server never served the request: its caller is gone.
    case refused(ServerRefusal)
}

/// Why the server served no answer to a request.
package enum ServerRefusal: Sendable, Hashable {
    /// The caller's crash-world incarnation is dead: a dead process's calls never arrive and its answers are never
    /// read.
    case callerDead
    /// The caller's task was cancelled before the answer came.
    case cancelled
}

/// An answer as it leaves the server: shaped, with its headers and encoded body.
package struct DeliveredResponse: Sendable, Equatable {
    /// The HTTP status.
    package let status: Int
    /// Every header, `Content-Type` and `Date` included.
    package let headers: ResponseHeaders
    /// The body bytes.
    package let body: [UInt8]
    /// The `Date` header as a server instant; unknown when the shaping left it out.
    package let serverDate: Knowledge<ServerInstant>

    /// An answer.
    package init(status: Int, headers: ResponseHeaders, body: [UInt8], serverDate: Knowledge<ServerInstant>) {
        self.status = status
        self.headers = headers
        self.body = body
        self.serverDate = serverDate
    }
}
