package import FabricCore
package import FabricTestTime
package import Foundation
internal import Synchronization

/// A scripted stand-in for the request coordinator that records what it was asked and answers from a script.
///
/// Tests enqueue outcomes for a route (method and path) and run the code under test against the sender; the
/// sender answers in order, remembers every request, and refuses a request nobody scripted instead of
/// inventing an answer. It models what `RequestSender` returns, a body with its status and the homeserver's
/// `Date`, or one `FailureClass`, without naming FabricAPI's types: FabricAPI declares `RequestSender` and
/// `Endpoint` one wave later, and its owner adds the conformance in this folder by mapping an endpoint to a
/// `FakeRequest` and an outcome back to a `Received` value (PLAN W0.6 hand-off).
///
/// A route scripted with `enqueueHold(for:)` keeps its next request pending until the test answers it with
/// `answerPending(_:with:)`. A pending request is a tracked wait (backbone 3.7, docs/TESTING.md 2): the task that
/// sent it is idle, so the test's `ManualTimeSource.settle()` returns while it is pending, and
/// `untilPending(atLeast:)` resumes when the n-th request arrives, with no polling.
///
/// ```swift
/// let time = ManualTimeSource()
/// let sender = FakeRequestSender(time: time.timeSource)
/// await sender.enqueue(.response(status: 200, body: SyntheticSyncBody(...).data), for: FakeRoute(.get, "/sync"))
/// let received = try await sender.send(FakeRequest(.get, "/sync"))
/// ```
package actor FakeRequestSender {
    /// Scripted steps per route, oldest first.
    private var scripts: [FakeRoute: [ScriptStep]] = [:]
    /// Every request received, in arrival order.
    private var received: [FakeRequest] = []
    /// Requests held by the script until the test answers them, oldest first. Kept outside the actor's isolation,
    /// since a cancelled sender takes its request back from a synchronous cancellation handler.
    private nonisolated let held = Mutex(PendingRequests())
    /// Counts pending requests for `untilPending(atLeast:)`.
    private nonisolated let pending = CountWaiters()
    /// The process's clocks, whose continuous reading stamps every answer's `receivedAt` as the coordinator's
    /// receipts do (backbone 3.7, CR-W6-4).
    package nonisolated let time: TimeSource

    /// A sender with an empty script, stamping receipts on `time`: the test's `ManualTimeSource.timeSource`.
    package init(time: TimeSource) {
        self.time = time
    }

    /// Scripts the next outcome of `route`; with `.once` it is used for one request, with `.always` it stays
    /// at the end of the route's script and answers every later request too.
    package func enqueue(_ outcome: FakeOutcome, for route: FakeRoute, delivery: FakeDelivery = .once) {
        scripts[route, default: []].append(.answer(outcome, delivery))
    }

    /// Scripts the next request of `route` to stay pending until `answerPending(_:with:)` answers it.
    package func enqueueHold(for route: FakeRoute) {
        scripts[route, default: []].append(.hold)
    }

    /// Records `request` and answers it from the script; a held request waits, as a tracked wait, until the test
    /// answers it, and throws `.cancelled` when its task is cancelled first.
    package func send(_ request: FakeRequest) async throws(FakeRequestFailure) -> FakeResponse {
        received.append(request)
        let route = FakeRoute(request.method, request.path)
        guard var queue = scripts[route], let next = queue.first else {
            throw .unscripted(request)
        }
        switch next {
        case .answer(_, .once), .hold:
            queue.removeFirst()
            scripts[route] = queue
        case .answer(_, .always):
            break
        }
        let outcome: FakeOutcome
        switch next {
        case .answer(let scripted, _):
            outcome = scripted
        case .hold:
            outcome = try await waitForAnswer(to: request)
        }
        switch outcome {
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

    /// The requests pending now, oldest first.
    package nonisolated var pendingRequests: [FakeRequest] {
        held.withLock { $0.requests.map(\.request) }
    }

    /// Returns once at least `count` requests are pending, or the calling task is cancelled.
    @discardableResult
    package nonisolated func untilPending(atLeast count: Int) async -> CountWait {
        await pending.wait(atLeast: count)
    }

    /// Answers the oldest pending request of `route` with `outcome` and returns it; absent when none is pending.
    @discardableResult
    package nonisolated func answerPending(_ route: FakeRoute, with outcome: FakeOutcome) -> FakeRequest? {
        let answered = held.withLock { state in
            let answered = state.take(route)
            pending.update(to: state.requests.count)
            return answered
        }
        answered?.resumer.resume(returning: outcome)
        return answered?.request
    }

    /// Parks the calling task until the test answers `request`.
    private nonisolated func waitForAnswer(to request: FakeRequest) async throws(FakeRequestFailure) -> FakeOutcome {
        let ticket = held.withLock { $0.issueTicket() }
        return try await withTaskCancellationHandler { () async throws(FakeRequestFailure) -> FakeOutcome in
            try await TrackedContinuation.wait { (resumer: TrackedResumer<FakeOutcome, FakeRequestFailure>) in
                let cancelled = held.withLock { state -> Bool in
                    if Task.isCancelled {
                        return true
                    }
                    state.requests.append(PendingRequest(ticket: ticket, request: request, resumer: resumer))
                    pending.update(to: state.requests.count)
                    return false
                }
                if cancelled {
                    resumer.resume(throwing: .cancelled(request))
                }
            }
        } onCancel: {
            let taken = held.withLock { state in
                let taken = state.take(ticket)
                pending.update(to: state.requests.count)
                return taken
            }
            taken?.resumer.resume(throwing: .cancelled(request))
        }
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
    /// The sending task was cancelled while the request was pending.
    case cancelled(FakeRequest)
}

/// One step of a route's script.
private enum ScriptStep: Sendable {
    /// Answer with the outcome, once or for every later request.
    case answer(FakeOutcome, FakeDelivery)
    /// Keep one request pending until the test answers it.
    case hold
}

/// The requests a script holds, with the tickets that let a cancelled sender take its own back.
private struct PendingRequests {
    /// Pending requests, oldest first.
    var requests: [PendingRequest] = []
    /// The last ticket handed out.
    private var lastTicket = 0

    /// A ticket for a request about to be held.
    mutating func issueTicket() -> Int {
        lastTicket += 1
        return lastTicket
    }

    /// Removes and returns the oldest pending request of `route`.
    mutating func take(_ route: FakeRoute) -> PendingRequest? {
        guard let index = requests.firstIndex(where: { FakeRoute($0.request.method, $0.request.path) == route }) else {
            return nil
        }
        return requests.remove(at: index)
    }

    /// Removes and returns the pending request of `ticket`.
    mutating func take(_ ticket: Int) -> PendingRequest? {
        guard let index = requests.firstIndex(where: { $0.ticket == ticket }) else {
            return nil
        }
        return requests.remove(at: index)
    }
}

/// A request waiting for the test's answer.
private struct PendingRequest {
    /// Its place among the held requests.
    let ticket: Int
    /// What was sent.
    let request: FakeRequest
    /// Ends the sender's wait.
    let resumer: TrackedResumer<FakeOutcome, FakeRequestFailure>
}
