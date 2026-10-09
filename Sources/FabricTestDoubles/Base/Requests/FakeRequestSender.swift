package import FabricCore
package import Foundation

/// A scripted stand-in for the request coordinator that records what it was asked and answers from a script.
///
/// Tests enqueue outcomes for a route (method and path) and run the code under test against the sender; the
/// sender answers in order, remembers every request, and refuses a request nobody scripted instead of
/// inventing an answer. It models what `RequestSender` returns, a body with its status and the homeserver's
/// `Date`, or one `FailureClass`, without naming FabricAPI's types: FabricAPI declares `RequestSender` and
/// `Endpoint` one wave later, and its owner adds the conformance in this folder by mapping an endpoint to a
/// `FakeRequest` and an outcome back to a `Received` value (PLAN W0.6 hand-off).
///
/// ```swift
/// let sender = FakeRequestSender()
/// await sender.enqueue(.response(status: 200, body: SyntheticSyncBody(...).data), for: FakeRoute(.get, "/sync"))
/// let received = try await sender.send(FakeRequest(.get, "/sync"))
/// ```
package actor FakeRequestSender {
    /// Scripted outcomes per route, oldest first.
    private var scripts: [FakeRoute: [ScriptedOutcome]] = [:]
    /// Every request received, in arrival order.
    private var received: [FakeRequest] = []
    /// The process's clocks, whose continuous reading stamps every answer's `receivedAt` as the coordinator's
    /// receipts do (backbone 3.7, CR-W6-4).
    package nonisolated let time: TimeSource

    /// A sender with an empty script, stamping receipts on `time`.
    package init(time: TimeSource = .system) {
        self.time = time
    }

    /// Scripts the next outcome of `route`; with `.once` it is used for one request, with `.always` it stays
    /// at the end of the route's script and answers every later request too.
    package func enqueue(_ outcome: FakeOutcome, for route: FakeRoute, delivery: FakeDelivery = .once) {
        scripts[route, default: []].append(ScriptedOutcome(outcome: outcome, delivery: delivery))
    }

    /// Records `request` and answers it from the script.
    package func send(_ request: FakeRequest) throws(FakeRequestFailure) -> FakeResponse {
        received.append(request)
        let route = FakeRoute(request.method, request.path)
        guard var queue = scripts[route], let next = queue.first else {
            throw .unscripted(request)
        }
        switch next.delivery {
        case .once:
            queue.removeFirst()
            scripts[route] = queue
        case .always:
            break
        }
        switch next.outcome {
        case .response(let response): return response
        case .failure(let failure): throw .failed(failure)
        }
    }

    /// Every request received so far, in arrival order.
    package var requests: [FakeRequest] { received }

    /// The requests received for one route, in arrival order.
    package func requests(to route: FakeRoute) -> [FakeRequest] {
        received.filter { FakeRoute($0.method, $0.path) == route }
    }
}

/// One request as the fake sees it: enough to match a route and to assert on what was sent.
package struct FakeRequest: Sendable, Hashable {
    /// The HTTP method.
    package let method: FakeMethod
    /// The path with its query, such as `/_matrix/client/v3/sync?timeout=0`.
    package let path: String
    /// The body bytes of a write, absent for a read.
    package let body: Data?

    /// A request to `path`.
    package init(_ method: FakeMethod, _ path: String, body: Data? = nil) {
        self.method = method
        self.path = path
        self.body = body
    }
}

/// The key a script is organised by: a method and a path.
package struct FakeRoute: Sendable, Hashable {
    /// The HTTP method.
    package let method: FakeMethod
    /// The path with its query, matched exactly.
    package let path: String

    /// A route.
    package init(_ method: FakeMethod, _ path: String) {
        self.method = method
        self.path = path
    }
}

/// An HTTP method.
package enum FakeMethod: Sendable, Hashable {
    /// `GET`.
    case get
    /// `PUT`.
    case put
    /// `POST`.
    case post
    /// `DELETE`.
    case delete
}

/// What a scripted route does when a request arrives.
package enum FakeOutcome: Sendable, Equatable {
    /// The server answers.
    case response(FakeResponse)
    /// The request fails with this classification (backbone 5.1).
    case failure(FailureClass)

    /// A response with `status` and `body` and no `Date` header.
    package static func response(status: Int, body: Data) -> FakeOutcome {
        .response(FakeResponse(status: status, body: body, serverDate: .unknown(.notReportedByServer)))
    }
}

/// A server answer with the transport facts consumers need (`Received`, ES 1.3.2).
package struct FakeResponse: Sendable, Equatable {
    /// The HTTP status.
    package let status: Int
    /// The body bytes.
    package let body: Data
    /// The homeserver's `Date` header as a server instant; unknown when the response carried none.
    package let serverDate: Knowledge<ServerInstant>

    /// A response.
    package init(status: Int, body: Data, serverDate: Knowledge<ServerInstant>) {
        self.status = status
        self.body = body
        self.serverDate = serverDate
    }
}

/// How long a scripted outcome stays in its route's script.
package enum FakeDelivery: Sendable, Equatable {
    /// Answers one request, then is spent.
    case once
    /// Answers every request that reaches it.
    case always
}

/// Why `FakeRequestSender.send` did not return a response.
package enum FakeRequestFailure: Error, Sendable, Equatable {
    /// Nothing is scripted for the request's route, or its script is spent.
    case unscripted(FakeRequest)
    /// The script says the request fails with this class.
    case failed(FailureClass)
}

/// An outcome in a route's script with how long it stays.
private struct ScriptedOutcome: Sendable {
    /// What the route does.
    let outcome: FakeOutcome
    /// Whether it is spent after one use.
    let delivery: FakeDelivery
}
