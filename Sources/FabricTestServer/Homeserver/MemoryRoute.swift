package import FabricCore

/// A stateful route of `MemoryHomeserver`: server behaviour a test does not script answer by answer (sends stored and
/// echoed, to-device messages queued for the next `/sync`, key counts). Each route is checked once against tuwunel in
/// FabricInteropTests (docs/TESTING.md 2, "Servers").
///
/// `respond` runs inside the server's critical section, at the instant the request arrives, so a route's decision and
/// its answers to other parked requests are atomic with the arrival: a test that awaits the request never sees it
/// half handled. It must not call the server; it acts through the `RouteContext` it is handed, and keeps its own state
/// behind a lock of its own (taken after the server's, never the other way round).
package struct MemoryRoute: Sendable {
    /// The name the request log records for answers the route gives.
    package let name: String
    /// The requests the route serves.
    package let match: RequestPattern
    /// The decision for one arriving request.
    package let respond: @Sendable (ServerRequest, inout RouteContext) -> RouteReply

    /// A route named `name` serving `match`.
    package init(
        _ name: String, serving match: RequestPattern,
        respond: @escaping @Sendable (ServerRequest, inout RouteContext) -> RouteReply
    ) {
        self.name = name
        self.match = match
        self.respond = respond
    }
}

/// What a route does with an arriving request.
package enum RouteReply: Sendable, Equatable {
    /// Answers it now.
    case answer(ServerOutcome)
    /// Parks it until the test, another route or a stimulus answers it (a `/sync` with nothing to deliver yet).
    case park
    /// Leaves it to the next route, then to the server's own rules.
    case pass
}

/// What a route, or a stimulus through `MemoryHomeserver.update(_:)`, sees of the server and does to it: the server
/// clock, the parked requests, and answers to them. The answers are delivered once the critical section ends.
package struct RouteContext: Sendable {
    /// The server's wall clock now.
    package let now: ServerInstant
    /// The requests parked when the context was made, oldest first.
    package let parked: [ParkedRequest]
    /// The answers given, in order.
    private(set) var answers: [ContextAnswer] = []

    /// A context at `now` over `parked`.
    init(now: ServerInstant, parked: [ParkedRequest]) {
        self.now = now
        self.parked = parked
    }

    /// The parked requests `match` names, oldest first.
    package func parked(matching match: RequestPattern) -> [ParkedRequest] {
        parked.filter { match.matches($0.request) }
    }

    /// Answers the parked request `exchange` with `outcome`; an exchange no longer parked, or answered already in this
    /// context, is left alone.
    package mutating func answer(_ exchange: ServerExchangeID, with outcome: ServerOutcome) {
        guard !answers.contains(where: { $0.exchange == exchange }) else {
            return
        }
        answers.append(ContextAnswer(exchange: exchange, outcome: outcome))
    }
}

/// A parked request as a route sees it.
package struct ParkedRequest: Sendable, Equatable {
    /// Its exchange in the request log.
    package let exchange: ServerExchangeID
    /// The request.
    package let request: ServerRequest
}

/// One answer a context gave.
struct ContextAnswer: Sendable {
    /// The exchange answered.
    let exchange: ServerExchangeID
    /// The answer.
    let outcome: ServerOutcome
}
